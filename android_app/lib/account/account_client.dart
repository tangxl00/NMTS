import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import '../services/nmts_cloud.dart';

const accountModes = {'invite': '邀请注册', 'open': '开放注册', 'closed': '关闭注册'};
const accountRoles = {'owner': '超级管理员', 'admin': '管理员', 'user': '普通用户'};

class AccountException implements Exception {
  const AccountException(this.message);
  final String message;
  @override
  String toString() => message;
}

class AccountUser {
  const AccountUser({required this.id, required this.name, required this.role, this.until});
  final String id;
  final String name;
  final String role;
  final int? until;
  bool get canManage => role == 'owner' || role == 'admin';

  factory AccountUser.parse(Object? value) {
    if (value is! Map || value['id'] is! String ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(value['id'] as String) ||
        value['name'] is! String || (value['name'] as String).isEmpty ||
        !accountRoles.containsKey(value['role']) || value['disabled'] != false ||
        (value['until'] != null && value['until'] is! int)) {
      throw const AccountException('无法确认账号状态，请重试');
    }
    final until = value['until'] as int?;
    if (until != null && until <= DateTime.now().millisecondsSinceEpoch) {
      throw const AccountException('账号已到期，请联系管理员');
    }
    return AccountUser(id: value['id'] as String, name: value['name'] as String,
        role: value['role'] as String, until: until);
  }
}

class AccountReply {
  const AccountReply(this.status, this.data, {this.cookies = const []});
  final int status;
  final Map<String, dynamic> data;
  final List<String> cookies;
}

typedef AccountTransport = Future<AccountReply> Function(Uri uri, String method,
    Map<String, String> headers, Map<String, dynamic>? body);

abstract class AccountTokenStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> clear();
}

class PreferenceAccountTokenStore implements AccountTokenStore {
  static const key = 'nmtsAccountSessionV1';
  @override
  Future<String?> read() async => (await SharedPreferences.getInstance()).getString(key);
  @override
  Future<void> write(String value) async {
    if (!await (await SharedPreferences.getInstance()).setString(key, value)) {
      throw const AccountException('无法保存登录状态，请重试');
    }
  }
  @override
  Future<void> clear() async {
    if (!await (await SharedPreferences.getInstance()).remove(key)) {
      throw const AccountException('无法清除登录状态，请重试');
    }
  }
}

/// NMTS has an isolated cookie jar. Passwords are never stored. Non-remembered
/// sessions stay in this process; remembered sessions are bound to the endpoint.
class NmtsAccountClient {
  NmtsAccountClient({AccountTransport? transport, AccountTokenStore? store,
    String? Function(String)? endpoint})
      : _transport = transport ?? _send,
        _store = store ?? PreferenceAccountTokenStore(),
        _endpoint = endpoint ?? NmtsCloud.endpoint;

  static final shared = NmtsAccountClient();
  static const cookieName = '__Secure-nmts_sid';
  static final _tokenPattern = RegExp(r'^[0-9a-f]{32}\.[A-Za-z0-9_-]{43}$');
  final AccountTransport _transport;
  final AccountTokenStore _store;
  final String? Function(String) _endpoint;
  String? _token;
  bool _loaded = false;
  Future<void>? _loadingStore;
  bool _mutation = false;
  int _revision = 0;
  AccountUser? user;
  String mode = 'invite';
  bool setup = false;
  bool get configured => _uri('session') != null;

  Uri? _uri(String action) {
    final uri = Uri.tryParse(_endpoint('accounts/$action') ?? '');
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty &&
        uri.userInfo.isEmpty && !uri.hasQuery && !uri.hasFragment &&
        (!uri.hasPort || uri.port == 443) ? uri : null;
  }

  String get _scope => _uri('session')?.resolve('./').toString() ?? '';

  Future<void> _load() async {
    if (_loaded) return;
    try {
      await (_loadingStore ??= _readStored());
      _loaded = true;
    } finally {
      _loadingStore = null;
    }
  }

  Future<void> _readStored() async {
    final saved = await _store.read();
    if (saved == null) return;
    try {
      final record = jsonDecode(saved);
      if (record is Map && record['scope'] == _scope && record['token'] is String &&
          _tokenPattern.hasMatch(record['token'] as String) && record['expires'] is int &&
          (record['expires'] as int) > DateTime.now().millisecondsSinceEpoch) {
        _token = record['token'] as String;
        return;
      }
    } on FormatException {
      // Corrupt or obsolete records cannot establish a logged-in session.
    }
    await _store.clear();
  }

  Future<void> _forget() async {
    _token = null;
    user = null;
    await _store.clear();
  }

  Future<AccountReply> _request(String action, [Map<String, dynamic>? body]) async {
    final revision = _revision;
    final uri = _uri(action);
    if (uri == null) throw const AccountException('此版本尚未配置 NMTS 账号服务');
    await _load();
    final headers = <String, String>{'X-NMTS': '1'};
    if (_token != null) headers['Cookie'] = '$cookieName=$_token';
    if (user != null) headers['X-NMTS-Account'] = user!.id;
    AccountReply reply;
    try {
      reply = await _transport(uri, action == 'session' ? 'GET' : 'POST', headers, body)
          .timeout(const Duration(seconds: 15));
    } on AccountException {
      rethrow;
    } catch (_) {
      throw const AccountException('无法连接 NMTS 账号服务，请检查网络后重试');
    }
    if (reply.status < 200 || reply.status >= 300) {
      if (revision == _revision && (reply.status == 401 || reply.status == 409) && user != null &&
          action != 'login' && action != 'register' && action != 'setup') {
        await _forget();
      }
      final message = reply.data['error'];
      throw AccountException(message is String && message.isNotEmpty
          ? message : '操作失败，请重试');
    }
    return reply;
  }

  Future<void> refresh() async {
    if (_mutation) return;
    final ticket = ++_revision;
    final reply = await _request('session');
    if (ticket != _revision) return;
    if (!accountModes.containsKey(reply.data['mode']) || reply.data['setup'] is! bool) {
      throw const AccountException('无法确认账号服务状态，请重试');
    }
    final next = reply.data['user'] == null ? null : AccountUser.parse(reply.data['user']);
    if (next != null && (_token == null || !_token!.startsWith('${next.id}.'))) {
      throw const AccountException('无法确认登录状态，请重新登录');
    }
    if (next == null) await _forget();
    user = next;
    mode = reply.data['mode'] as String;
    setup = reply.data['setup'] as bool;
  }

  Future<void> authenticate(String action, {required String name, required String password,
    required bool remember, String? code, String? key}) async {
    if (_mutation) throw const AccountException('正在处理，请稍候');
    _mutation = true;
    ++_revision;
    try {
      final reply = await _request(action, {'name': name.trim(), 'password': password,
        'remember': remember, if (code != null) 'code': code, if (key != null) 'key': key});
      final next = AccountUser.parse(reply.data['user']);
      String? token;
      int? seconds;
      for (final raw in reply.cookies) {
        final cookie = Cookie.fromSetCookieValue(raw);
        if (cookie.name == cookieName) { token = cookie.value; seconds = cookie.maxAge; }
      }
      if (token == null || !_tokenPattern.hasMatch(token) ||
          !token.startsWith('${next.id}.') || !accountModes.containsKey(reply.data['mode'])) {
        throw const AccountException('未收到有效的登录凭据，请重试');
      }
      if (remember) {
        if (seconds == null || seconds <= 0 || seconds > 30 * 86400) {
          throw const AccountException('无法确认登录有效期，请重试');
        }
        await _store.write(jsonEncode({'scope': _scope, 'token': token,
          'expires': DateTime.now().millisecondsSinceEpoch + seconds * 1000}));
      } else {
        await _store.clear();
      }
      _token = token;
      user = next;
      mode = reply.data['mode'] as String;
      setup = false;
    } finally {
      _mutation = false;
    }
  }

  Future<Map<String, dynamic>> action(String action, Map<String, dynamic> body) async {
    if (_mutation) throw const AccountException('正在处理，请稍候');
    _mutation = true;
    ++_revision;
    try {
      final reply = await _request(action, body);
      if (action == 'password' || action == 'logout') await _forget();
      if (action == 'mode' && accountModes.containsKey(body['mode'])) mode = body['mode'] as String;
      return reply.data;
    } finally {
      _mutation = false;
    }
  }

  static Future<AccountReply> _send(Uri uri, String method,
      Map<String, String> headers, Map<String, dynamic>? body) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    Future<AccountReply> send() async {
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      headers.forEach((name, value) => request.headers.set(name, value));
      request.headers.set(HttpHeaders.userAgentHeader, 'NMTS Android');
      if (method == 'POST') {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body ?? <String, dynamic>{}));
      }
      final response = await request.close();
      final bytes = <int>[];
      await for (final chunk in response) {
        bytes.addAll(chunk);
        if (bytes.length > 262144) throw const AccountException('账号服务响应过大，请重试');
      }
      final value = jsonDecode(utf8.decode(bytes));
      if (value is! Map<String, dynamic>) throw const AccountException('账号服务响应有误，请重试');
      return AccountReply(response.statusCode, value,
          cookies: response.headers[HttpHeaders.setCookieHeader] ?? const []);
    }
    try {
      return await send().timeout(const Duration(seconds: 14));
    } finally {
      client.close(force: true);
    }
  }
}

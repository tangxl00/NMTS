import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/account/account_client.dart';

const _id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _token = '$_id.' 'bbbbbbbbbb' 'bbbbbbbbbb' 'bbbbbbbbbb' 'bbbbbbbbbb' 'bbb';
const _user = {'id': _id, 'name': '听书用户', 'role': 'user', 'until': null, 'disabled': false};
const _cookie = '__Secure-nmts_sid=$_token; Path=/nmts/accounts/; HttpOnly; Secure; SameSite=Strict';

class MemoryAccountStore implements AccountTokenStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String value) async { this.value = value; }
  @override
  Future<void> clear() async { value = null; }
}

String? _endpoint(String path) => 'https://example.test/nmts/$path';

void main() {
  test('ordinary login sends isolated cookie only in memory and never stores password', () async {
    final store = MemoryAccountStore();
    final requests = <Map<String, String>>[];
    final client = NmtsAccountClient(store: store, endpoint: _endpoint,
      transport: (uri, method, headers, body) async {
        expect(uri.toString(), startsWith('https://example.test/nmts/accounts/'));
        expect(headers['X-NMTS'], '1');
        expect(headers.containsKey('X-Reader'), false);
        requests.add(headers);
        if (uri.path.endsWith('/login')) {
          expect(method, 'POST');
          expect(body, {'name': '听书用户', 'password': 'password123', 'remember': false});
          return const AccountReply(200, {'user': _user, 'mode': 'invite'}, cookies: [_cookie]);
        }
        expect(method, 'GET');
        return const AccountReply(200, {'user': _user, 'mode': 'invite', 'setup': false});
      });
    await client.authenticate('login', name: ' 听书用户 ', password: 'password123', remember: false);
    expect(store.value, isNull);
    await client.refresh();
    expect(client.user!.id, _id);
    expect(requests.last['Cookie'], '__Secure-nmts_sid=$_token');
    expect(requests.last['X-NMTS-Account'], _id);
  });

  test('remembered sessions are scoped to the service and require live verification', () async {
    final store = MemoryAccountStore();
    final client = NmtsAccountClient(store: store, endpoint: _endpoint,
      transport: (_, _, _, _) async => const AccountReply(200,
        {'user': _user, 'mode': 'invite'}, cookies: ['$_cookie; Max-Age=2592000']));
    await client.authenticate('login', name: '听书用户', password: 'password123', remember: true);
    final saved = jsonDecode(store.value!) as Map;
    expect(saved['scope'], 'https://example.test/nmts/accounts/');
    expect(store.value!.contains('password123'), false);
    final restored = NmtsAccountClient(store: store, endpoint: _endpoint,
      transport: (_, _, headers, _) async {
        expect(headers['Cookie'], '__Secure-nmts_sid=$_token');
        expect(headers.containsKey('X-NMTS-Account'), false);
        return const AccountReply(200, {'user': null, 'mode': 'closed', 'setup': false});
      });
    expect(restored.user, isNull);
    await restored.refresh();
    expect(restored.user, isNull);
    expect(store.value, isNull);
  });

  test('changing endpoint never forwards another endpoint session', () async {
    final store = MemoryAccountStore()..value = jsonEncode({'scope': 'https://old.test/nmts/accounts/',
      'token': _token, 'expires': DateTime.now().millisecondsSinceEpoch + 60000});
    final client = NmtsAccountClient(store: store, endpoint: _endpoint,
      transport: (_, _, headers, _) async {
        expect(headers.containsKey('Cookie'), false);
        return const AccountReply(200, {'user': null, 'mode': 'invite', 'setup': false});
      });
    await client.refresh();
    expect(store.value, isNull);
  });

  test('late anonymous refresh cannot overwrite a successful login', () async {
    final pending = Completer<AccountReply>();
    final started = Completer<void>();
    final client = NmtsAccountClient(store: MemoryAccountStore(), endpoint: _endpoint,
      transport: (uri, _, _, _) async {
        if (uri.path.endsWith('/session')) { started.complete(); return pending.future; }
        return const AccountReply(200, {'user': _user, 'mode': 'open'}, cookies: [_cookie]);
      });
    final refresh = client.refresh();
    await started.future;
    await client.authenticate('register', name: '听书用户', password: 'password123', remember: false);
    pending.complete(const AccountReply(200, {'user': null, 'mode': 'closed', 'setup': false}));
    await refresh;
    expect(client.user!.id, _id);
    expect(client.mode, 'open');
  });

  test('missing cookie is rejected and authorization failure clears only account session', () async {
    final store = MemoryAccountStore();
    var scenario = 'missing';
    final client = NmtsAccountClient(store: store, endpoint: _endpoint,
      transport: (_, _, _, _) async {
        if (scenario == 'denied') return const AccountReply(401, {'error': '登录已失效，请重新登录'});
        return AccountReply(200, const {'user': _user, 'mode': 'invite'},
          cookies: scenario == 'missing' ? const [] : const ['$_cookie; Max-Age=2592000']);
      });
    await expectLater(client.authenticate('login', name: '听书用户', password: 'password123', remember: true),
      throwsA(isA<AccountException>()));
    expect(client.user, isNull);
    scenario = 'valid';
    await client.authenticate('login', name: '听书用户', password: 'password123', remember: true);
    scenario = 'denied';
    await expectLater(client.action('devices', {'id': _id}), throwsA(isA<AccountException>()));
    expect(client.user, isNull);
    expect(store.value, isNull);
  });

  test('unsafe service URLs are rejected before transport', () async {
    var sent = false;
    final client = NmtsAccountClient(store: MemoryAccountStore(),
      endpoint: (_) => 'http://example.test/nmts/accounts/session',
      transport: (_, _, _, _) async { sent = true; return const AccountReply(200, {}); });
    expect(client.configured, false);
    await expectLater(client.refresh(), throwsA(isA<AccountException>()));
    expect(sent, false);
  });
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'account_client.dart';

class NmtsAccountEntry extends StatelessWidget {
  const NmtsAccountEntry({super.key});

  @override
  Widget build(BuildContext context) => ListTile(
    title: const Text('账户'),
    subtitle: const Text('登录、注册与账号管理'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => const NmtsAccountScreen(),
    )),
  );
}

class NmtsAccountScreen extends StatefulWidget {
  const NmtsAccountScreen({super.key, this.client});
  final NmtsAccountClient? client;

  @override
  State<NmtsAccountScreen> createState() => _NmtsAccountScreenState();
}

class _NmtsAccountScreenState extends State<NmtsAccountScreen> with WidgetsBindingObserver {
  late final NmtsAccountClient _client = widget.client ?? NmtsAccountClient.shared;
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _code = TextEditingController();
  final _setupKey = TextEditingController();
  Timer? _timer;
  bool _loading = true;
  bool _busy = false;
  bool _signup = false;
  bool _remember = true;
  bool _obscured = true;
  String _message = '';
  bool _error = false;
  bool get _creating => _signup || _client.setup;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_refresh(silent: true));
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh(silent: true));
  }

  Future<void> _refresh({bool silent = false}) async {
    if (_busy) return;
    if (!silent) setState(() => _loading = true);
    await _run(() async {
      await _client.refresh();
      if (_client.mode == 'closed') _signup = false;
    }, clearMessage: !silent);
    if (mounted) setState(() => _loading = false);
  }

  Future<bool> _run(Future<void> Function() work, {String success = '', bool clearMessage = true}) async {
    if (_busy) return false;
    setState(() {
      _busy = true;
      if (clearMessage) _message = '';
    });
    try {
      await work();
      if (mounted) setState(() {
        if (clearMessage || success.isNotEmpty) { _message = success; _error = false; }
      });
      return true;
    } catch (error) {
      if (mounted) setState(() { _message = error.toString(); _error = true; });
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    if (_busy || !(_form.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();
    final ok = await _run(() async {
      await _client.authenticate(_client.setup ? 'setup' : _signup ? 'register' : 'login',
        name: _name.text, password: _password.text, remember: _remember,
        code: _signup && _client.mode == 'invite' ? _code.text.trim() : null,
        key: _client.setup ? _setupKey.text.trim() : null);
      _password.clear(); _confirm.clear(); _code.clear(); _setupKey.clear();
    }, success: '登录成功');
    if (ok && mounted) setState(() => _signup = false);
  }

  Future<void> _changePassword() async {
    final previous = TextEditingController();
    final next = TextEditingController();
    final confirm = TextEditingController();
    final key = GlobalKey<FormState>();
    final approved = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: const Text('修改密码'),
      content: SingleChildScrollView(child: Form(key: key, child: Column(
        mainAxisSize: MainAxisSize.min, children: [
          TextFormField(controller: previous, obscureText: true, autocorrect: false,
            enableSuggestions: false, decoration: const InputDecoration(labelText: '当前密码'),
            validator: _validatePassword),
          TextFormField(controller: next, obscureText: true, autocorrect: false,
            enableSuggestions: false, decoration: const InputDecoration(labelText: '新密码'),
            validator: _validatePassword),
          TextFormField(controller: confirm, obscureText: true, autocorrect: false,
            enableSuggestions: false, decoration: const InputDecoration(labelText: '确认新密码'),
            validator: (v) => v == next.text ? null : '两次输入的密码不一致'),
          const Padding(padding: EdgeInsets.only(top: 12),
            child: Text('修改后所有设备需要重新登录。')),
        ],
      ))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('取消')),
        TextButton(onPressed: () { if (key.currentState!.validate()) Navigator.pop(dialog, true); },
          child: const Text('修改')),
      ],
    ));
    final oldValue = previous.text, newValue = next.text;
    previous.dispose(); next.dispose(); confirm.dispose();
    if (approved == true && mounted) {
      await _run(() async { await _client.action('password', {'previous': oldValue, 'password': newValue}); },
        success: '密码已修改，请重新登录');
    }
  }

  String? _validatePassword(String? value) => value != null && value.length >= 8 &&
      value.length <= 128 && value.trim().isNotEmpty ? null : '密码需为 8 至 128 个字符，不能全为空格';

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    for (final controller in [_name, _password, _confirm, _code, _setupKey]) { controller.dispose(); }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final user = _client.user;
    return Scaffold(
      appBar: AppBar(title: const Text('账户'), actions: [
        IconButton(tooltip: '刷新账号状态', onPressed: _busy ? null : _refresh, icon: const Icon(Icons.refresh)),
      ]),
      body: _loading ? const Center(child: CircularProgressIndicator()) : ListView(
        padding: const EdgeInsets.all(20), children: [
          Text(user == null ? _client.setup ? '创建超级管理员' : _signup ? '创建账号' : '欢迎回来' : user.name,
            style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 12),
          if (!_client.configured) const Text('此版本尚未配置 NMTS 账号服务，请联系管理员。'),
          if (user == null && _client.configured) _loginForm(),
          if (user != null) ...[
            Text('${accountRoles[user.role]} · ${user.until == null ? '不限期' : '${_date(user.until!)} 到期'}'),
            const SizedBox(height: 16),
            ListTile(title: const Text('修改密码'), trailing: const Icon(Icons.chevron_right),
              onTap: _busy ? null : _changePassword),
            ListTile(title: const Text('登录设备'), trailing: const Icon(Icons.chevron_right),
              onTap: _busy ? null : () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => _DevicesScreen(client: _client, userId: user.id)));
                if (mounted) await _refresh();
              }),
            if (user.canManage) ListTile(title: const Text('注册与邀请码管理'),
              trailing: const Icon(Icons.chevron_right), onTap: _busy ? null : () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => _AdministrationScreen(client: _client)));
                if (mounted) await _refresh();
              }),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: _busy ? null : () => _run(() async {
              await _client.action('logout', {});
            }, success: '已退出登录'), child: const Text('退出登录')),
          ],
          if (_busy) const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
          if (_message.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 16),
            child: Semantics(liveRegion: true, child: Text(_message, style: TextStyle(
              color: _error ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.primary)))),
          if (_error) TextButton(onPressed: _busy ? null : _refresh, child: const Text('重试')),
          const SizedBox(height: 24),
          Text('NMTS 账号独立于云端音源授权。当前书架、收听记录仍保存在本机，切换账号不会切换或同步这些数据。',
            style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }

  Widget _loginForm() => AutofillGroup(child: Form(key: _form, child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(_client.setup ? '仅首次设置，请输入服务管理员持有的一次性初始化密钥。' :
        _signup ? _client.mode == 'invite' ? '凭邀请码加入牛马听书' : '注册你的牛马听书账号' : '使用用户名和密码登录牛马听书'),
      const SizedBox(height: 20),
      if (_client.setup) TextFormField(controller: _setupKey, obscureText: true,
        autocorrect: false, enableSuggestions: false, enabled: !_busy,
        decoration: const InputDecoration(labelText: '一次性初始化密钥', border: OutlineInputBorder()),
        validator: (v) => v == null || v.trim().isEmpty ? '请输入管理员初始化密钥' : null),
      if (_signup && _client.mode == 'invite') ...[
        TextFormField(controller: _code, enabled: !_busy, autocorrect: false, enableSuggestions: false,
          decoration: const InputDecoration(labelText: '邀请码', border: OutlineInputBorder()),
          validator: (v) => v == null || v.trim().isEmpty ? '请输入邀请码' : null),
        const SizedBox(height: 16),
      ],
      if (_client.setup) const SizedBox(height: 16),
      TextFormField(controller: _name, enabled: !_busy, autocorrect: false, enableSuggestions: false,
        autofillHints: const [AutofillHints.username], textInputAction: TextInputAction.next,
        decoration: const InputDecoration(labelText: '用户名', helperText: '2 至 24 位中文、字母、数字或下划线', border: OutlineInputBorder()),
        validator: (v) => RegExp(r'^[a-zA-Z0-9_\u4e00-\u9fff]{2,24}$').hasMatch(v?.trim() ?? '')
            ? null : '请输入符合要求的用户名'),
      const SizedBox(height: 16),
      TextFormField(controller: _password, enabled: !_busy, obscureText: _obscured, autocorrect: false, enableSuggestions: false,
        autofillHints: [_creating ? AutofillHints.newPassword : AutofillHints.password],
        decoration: InputDecoration(labelText: '密码', border: const OutlineInputBorder(), suffixIcon: IconButton(
          tooltip: _obscured ? '显示密码' : '隐藏密码', onPressed: () => setState(() => _obscured = !_obscured),
          icon: Icon(_obscured ? Icons.visibility_outlined : Icons.visibility_off_outlined))),
        validator: _validatePassword, onFieldSubmitted: (_) { if (!_creating) unawaited(_submit()); }),
      if (_creating) ...[
        const SizedBox(height: 16),
        TextFormField(controller: _confirm, enabled: !_busy, obscureText: true, autocorrect: false, enableSuggestions: false,
          decoration: const InputDecoration(labelText: '确认密码', border: OutlineInputBorder()),
          validator: (v) => v == _password.text ? null : '两次输入的密码不一致'),
      ],
      CheckboxListTile(contentPadding: EdgeInsets.zero, title: const Text('自动登录（最长 30 天）'),
        value: _remember, onChanged: _busy ? null : (v) => setState(() => _remember = v ?? false)),
      FilledButton(onPressed: _busy ? null : _submit,
        child: Text(_client.setup ? '创建超级管理员' : _signup ? '注册并登录' : '登录')),
      if (!_client.setup && _client.mode != 'closed') TextButton(onPressed: _busy ? null : () {
        setState(() { _signup = !_signup; _message = ''; _password.clear(); _confirm.clear(); });
      }, child: Text(_signup ? '已有账号，返回登录' : '注册账号')),
      if (_client.mode == 'closed' && !_client.setup) const Text('暂未开放新用户注册，已有账号可登录。'),
    ],
  )));
}

String _date(int milliseconds) {
  final d = DateTime.fromMillisecondsSinceEpoch(milliseconds);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

class _DevicesScreen extends StatefulWidget {
  const _DevicesScreen({required this.client, required this.userId});
  final NmtsAccountClient client;
  final String userId;
  @override
  State<_DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<_DevicesScreen> {
  List<Map<String, dynamic>> _devices = [];
  bool _busy = false;
  String _error = '';
  @override
  void initState() { super.initState(); unawaited(_load()); }
  Future<void> _load([String? device]) async {
    if (_busy) return;
    setState(() { _busy = true; _error = ''; });
    try {
      if (device != null) await widget.client.action('disconnect', {'id': widget.userId, 'device': device});
      final result = await widget.client.action('devices', {'id': widget.userId});
      final value = result['devices'];
      if (value is! List) throw const AccountException('设备列表响应有误');
      final devices = value.map((v) => Map<String, dynamic>.from(v as Map)).toList();
      if (mounted) setState(() => _devices = devices);
    } catch (error) { if (mounted) setState(() => _error = error.toString()); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('登录设备')),
    body: ListView(padding: const EdgeInsets.all(20), children: [
      const Text('每个账号最多保留两个登录会话。移除其他设备后，该设备需要重新登录。'),
      if (_busy) const LinearProgressIndicator(),
      if (_error.isNotEmpty) Text(_error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      for (final d in _devices) ListTile(title: Text('${d['device'] ?? '设备'}${d['current'] == true ? ' · 当前设备' : ''}'),
        subtitle: Text(d['expires'] is int ? '${_date(d['expires'] as int)} 到期' : ''),
        trailing: d['current'] == true ? null : TextButton(onPressed: _busy || d['id'] is! String
            ? null : () => _load(d['id'] as String), child: const Text('移除'))),
      TextButton(onPressed: _busy ? null : _load, child: const Text('刷新')),
    ]));
}

class _AdministrationScreen extends StatefulWidget {
  const _AdministrationScreen({required this.client});
  final NmtsAccountClient client;
  @override
  State<_AdministrationScreen> createState() => _AdministrationScreenState();
}

class _AdministrationScreenState extends State<_AdministrationScreen> {
  late String _mode = widget.client.mode;
  final _form = GlobalKey<FormState>();
  final _count = TextEditingController(text: '1');
  final _uses = TextEditingController(text: '1');
  final _days = TextEditingController(text: '30');
  final _ttl = TextEditingController(text: '7');
  bool _busy = false;
  String _message = '';
  bool _error = false;
  List<String> _codes = [];
  @override
  void dispose() { for (final c in [_count, _uses, _days, _ttl]) { c.dispose(); } super.dispose(); }
  Future<void> _run(Future<void> Function() work, String message) async {
    if (_busy) return;
    setState(() { _busy = true; _message = ''; });
    try { await work(); if (mounted) setState(() { _message = message; _error = false; }); }
    catch (error) { if (mounted) setState(() { _message = error.toString(); _error = true; }); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  Widget _number(String label, TextEditingController controller, int min, int max) => Padding(
    padding: const EdgeInsets.only(bottom: 14), child: TextFormField(controller: controller,
      enabled: !_busy, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: label,
        helperText: '$min 至 $max', border: const OutlineInputBorder()), validator: (v) {
        final n = int.tryParse(v ?? '');
        return n != null && n >= min && n <= max ? null : '请输入 $min 至 $max 的整数';
      }));
  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('注册与邀请码管理')),
    body: ListView(padding: const EdgeInsets.all(20), children: [
      DropdownButtonFormField<String>(initialValue: _mode, decoration: const InputDecoration(labelText: '注册方式'),
        items: accountModes.entries.map((e) => DropdownMenuItem(value: e.key, child: Text(e.value))).toList(),
        onChanged: _busy ? null : (v) { if (v != null) setState(() => _mode = v); }),
      const SizedBox(height: 12),
      FilledButton(onPressed: _busy ? null : () => _run(() async {
        await widget.client.action('mode', {'mode': _mode});
      }, '注册方式已保存'), child: const Text('保存注册方式')),
      const SizedBox(height: 28),
      Text('生成邀请码', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 16),
      Form(key: _form, child: Column(children: [
        _number('邀请码数量', _count, 1, 50), _number('每码可用次数', _uses, 1, 100),
        _number('账号有效天数（0 为不限期）', _days, 0, 3650), _number('邀请码有效天数', _ttl, 1, 3650),
      ])),
      FilledButton(onPressed: _busy ? null : () {
        if (!_form.currentState!.validate()) return;
        unawaited(_run(() async {
          final result = await widget.client.action('generate', {'count': int.parse(_count.text),
            'uses': int.parse(_uses.text), 'days': int.parse(_days.text), 'ttl': int.parse(_ttl.text)});
          final codes = result['codes'];
          if (codes is! List || codes.any((v) => v is! String)) throw const AccountException('邀请码响应有误');
          _codes = codes.cast<String>();
        }, '邀请码已生成，请在离开前复制保存'));
      }, child: const Text('生成邀请码')),
      if (_codes.isNotEmpty) ...[
        const SizedBox(height: 16), const Text('完整邀请码仅在本页显示，请妥善保存。'),
        SelectableText(_codes.join('\n')),
        TextButton(onPressed: () async {
          await Clipboard.setData(ClipboardData(text: _codes.join('\n')));
          if (mounted) setState(() { _message = '已复制邀请码'; _error = false; });
        }, child: const Text('复制全部邀请码')),
      ],
      if (_busy) const LinearProgressIndicator(),
      if (_message.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 16),
        child: Semantics(liveRegion: true, child: Text(_message, style: TextStyle(
          color: _error ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.primary)))),
    ]));
}

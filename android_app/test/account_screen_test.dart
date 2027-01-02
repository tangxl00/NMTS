import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/account/account_client.dart';
import 'package:tingyou/account/account_screen.dart';

class _MemoryStore implements AccountTokenStore {
  @override
  Future<String?> read() async => null;
  @override
  Future<void> write(String value) async {}
  @override
  Future<void> clear() async {}
}

Finder _field(String label) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == label);

void main() {
  testWidgets('invite registration validates confirmation before sending and preserves server errors', (tester) async {
    var registrations = 0;
    final client = NmtsAccountClient(store: _MemoryStore(),
      endpoint: (path) => 'https://example.test/nmts/$path',
      transport: (uri, _, _, body) async {
        if (uri.path.endsWith('/session')) return const AccountReply(200, {'user': null, 'mode': 'invite', 'setup': false});
        registrations++;
        expect(body!['code'], 'INVITE-CODE');
        return const AccountReply(400, {'error': '邀请码无效、已用完或已过期'});
      });
    await tester.pumpWidget(MaterialApp(home: NmtsAccountScreen(client: client)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('注册账号'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('邀请码'), 'INVITE-CODE');
    await tester.enterText(_field('用户名'), '听书用户');
    await tester.enterText(_field('密码'), 'password123');
    await tester.enterText(_field('确认密码'), 'different123');
    await tester.ensureVisible(find.text('注册并登录'));
    await tester.tap(find.text('注册并登录'));
    await tester.pumpAndSettle();
    expect(find.text('两次输入的密码不一致'), findsOneWidget);
    expect(registrations, 0);
    await tester.enterText(_field('确认密码'), 'password123');
    await tester.ensureVisible(find.text('注册并登录'));
    await tester.tap(find.text('注册并登录'));
    await tester.pumpAndSettle();
    expect(registrations, 1);
    expect(find.text('邀请码无效、已用完或已过期'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('closed registration hides signup while initialization requires a key', (tester) async {
    var setup = false;
    final client = NmtsAccountClient(store: _MemoryStore(),
      endpoint: (path) => 'https://example.test/nmts/$path',
      transport: (_, _, _, _) async => AccountReply(200, {'user': null, 'mode': 'closed', 'setup': setup}));
    await tester.pumpWidget(MaterialApp(home: NmtsAccountScreen(client: client)));
    await tester.pumpAndSettle();
    expect(find.text('注册账号'), findsNothing);
    expect(find.text('暂未开放新用户注册，已有账号可登录。'), findsOneWidget);
    setup = true;
    await tester.tap(find.byTooltip('刷新账号状态'));
    await tester.pumpAndSettle();
    expect(_field('一次性初始化密钥'), findsOneWidget);
    await tester.ensureVisible(find.widgetWithText(FilledButton, '创建超级管理员'));
    await tester.tap(find.widgetWithText(FilledButton, '创建超级管理员'));
    await tester.pumpAndSettle();
    expect(find.text('请输入管理员初始化密钥'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('missing endpoint displays configuration error without login form', (tester) async {
    final client = NmtsAccountClient(store: _MemoryStore(), endpoint: (_) => null);
    await tester.pumpWidget(MaterialApp(home: NmtsAccountScreen(client: client)));
    await tester.pumpAndSettle();
    expect(find.text('此版本尚未配置 NMTS 账号服务，请联系管理员。'), findsOneWidget);
    expect(find.byType(TextFormField), findsNothing);
    expect(find.text('重试'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

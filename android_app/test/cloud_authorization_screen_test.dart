import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/ios_style/cloud_authorization_screen.dart';
import 'package:tingyou/ios_style/tingyou_api.dart';
import 'package:tingyou/services/nmts_cloud.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('验证通过后才保存新码，输入框默认隐藏且成功后清空', (tester) async {
    String? validated;
    await tester.pumpWidget(MaterialApp(home: CloudAuthorizationScreen(
      serviceConfigured: true,
      validateToken: (token) async { validated = token; },
    )));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
    await tester.enterText(find.byType(TextField), '  new-personal-code-for-nmts-user-0001  ');
    await tester.pump();
    await tester.ensureVisible(find.widgetWithText(FilledButton, '验证并保存'));
    await tester.tap(find.widgetWithText(FilledButton, '验证并保存'));
    await tester.pumpAndSettle();
    expect(validated, 'new-personal-code-for-nmts-user-0001');
    expect(await NmtsCloudSession.read(), 'new-personal-code-for-nmts-user-0001');
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    expect(find.textContaining('已验证并保存'), findsOneWidget);
  });

  testWidgets('云端验证失败时保留原授权并展示具体错误', (tester) async {
    await NmtsCloudSession.save('old-personal-code-for-nmts-user-0001');
    await tester.pumpWidget(MaterialApp(home: CloudAuthorizationScreen(
      serviceConfigured: true,
      validateToken: (_) async { throw ApiException('云端授权码无效或已过期'); },
    )));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'invalid-code-for-nmts-user-0001');
    await tester.pump();
    await tester.ensureVisible(find.widgetWithText(FilledButton, '验证并保存'));
    await tester.tap(find.widgetWithText(FilledButton, '验证并保存'));
    await tester.pumpAndSettle();
    expect(await NmtsCloudSession.read(), 'old-personal-code-for-nmts-user-0001');
    expect(find.text('云端授权码无效或已过期'), findsOneWidget);
  });

  testWidgets('格式错误不访问云端，已保存授权码可独立清除', (tester) async {
    var validations = 0;
    await NmtsCloudSession.save('old-personal-code-for-nmts-user-0001');
    await tester.pumpWidget(MaterialApp(home: CloudAuthorizationScreen(
      serviceConfigured: true,
      validateToken: (_) async { validations++; },
    )));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'bad code');
    await tester.pump();
    await tester.ensureVisible(find.widgetWithText(FilledButton, '验证并保存'));
    await tester.tap(find.widgetWithText(FilledButton, '验证并保存'));
    await tester.pumpAndSettle();
    expect(validations, 0);
    expect(await NmtsCloudSession.read(), 'old-personal-code-for-nmts-user-0001');
    await tester.ensureVisible(find.text('清除云端授权码'));
    await tester.tap(find.text('清除云端授权码'));
    await tester.pumpAndSettle();
    expect(await NmtsCloudSession.read(), isNull);
    expect(find.text('云端授权码已清除'), findsOneWidget);
  });
}

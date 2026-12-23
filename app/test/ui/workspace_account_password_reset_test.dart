import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/features/account_page.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  late FakeServer server;
  late GlobalKey<NavigatorState> navigator;

  setUp(() {
    useFakeSecureStorage();
    server = FakeServer();
    navigator = GlobalKey<NavigatorState>();
  });

  Future<void> pumpApp(WidgetTester tester) async {
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 2600),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
  }

  Future<void> openAccountPage(WidgetTester tester, String waitForText) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const AccountPage()),
    );
    await waitFor(tester, find.text(waitForText), rounds: 150);
  }

  /// 在假服务端建好一个已经确认过邮箱的账号：找回密码因此收得到验证码。
  Future<void> seedVerifiedAccount(
    WidgetTester tester, {
    required String identifier,
  }) async {
    await tester.runAsync(() async {
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: server.client,
      );
      await client.register(
        identifier: identifier,
        password: 'password123',
        code: '123456',
      );
      client.dispose();
    });
  }

  testWidgets('重设密码成功之后清掉验证码与新密码并回到登录卡', (tester) async {
    const email = 'reset-ok@example.com';
    await seedVerifiedAccount(tester, identifier: email);
    await pumpApp(tester);
    await openAccountPage(tester, '忘记密码');

    await tester.tap(find.text('忘记密码'));
    await waitFor(
      tester,
      find.widgetWithText(forui.FButton, '发送验证码'),
      rounds: 150,
    );
    // 找回密码的表单按高度展开，等它到位再填邮箱。
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(EditableText).first, email);
    await tester.tap(find.widgetWithText(forui.FButton, '发送验证码'));
    await waitFor(
      tester,
      find.widgetWithText(forui.FButton, '重设密码'),
      rounds: 150,
    );
    await tester.pump(const Duration(milliseconds: 300));

    final cooling = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '60 秒后可重发'),
    );
    expect(cooling.onPress, isNull, reason: '冷却期间不能重复发送找回密码的验证码');
    final codeField = tester.widget<forui.FTextField>(
      find.widgetWithText(forui.FTextField, '邮件里的六位验证码'),
    );
    expect(codeField.autofillHints, const [AutofillHints.oneTimeCode]);
    await tester.pump(const Duration(seconds: 60));
    await tester.pump();
    expect(find.widgetWithText(forui.FButton, '重新发送'), findsOneWidget);

    final fields = find.byType(EditableText);
    await tester.enterText(
      fields.at(1),
      server.codeFor(email, 'reset_password')!,
    );
    await tester.enterText(fields.at(2), 'newpassword123');
    await tester.pump();
    // 新密码一栏的回车等于点“重设密码”。
    await tester.tap(fields.at(2));
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitFor(tester, find.textContaining('密码已经重设'), rounds: 150);

    // 找回密码的表单按高度收起，收完再看登录卡。
    await waitForGone(
      tester,
      find.widgetWithText(forui.FButton, '重设密码'),
      rounds: 150,
    );
    expect(find.text('忘记密码'), findsOneWidget);
    expect(
      find.byType(EditableText),
      findsNWidgets(2),
      reason: '验证码与新密码的输入清掉了',
    );
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text,
      email,
      reason: '邮箱留着，可以直接用新密码登录',
    );
    // 服务端一侧的密码已经换成新的：新密码可以登录，旧密码不行。
    await tester.runAsync(() async {
      final client = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: server.client,
      );
      final tokens = await client.login(
        identifier: email,
        password: 'newpassword123',
      );
      expect(tokens.userId, isNotEmpty);
      await expectLater(
        client.login(identifier: email, password: 'password123'),
        throwsA(isA<Exception>()),
      );
      client.dispose();
    });
    expect(tester.takeException(), isNull);
  });
}

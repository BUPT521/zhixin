// 登录与注册表单的形态切换与提交前校验：两种操作共用一张表单，顶部的分段
// 决定当前是哪一种，主按钮只有一颗；注册多一个确认密码，两次输入不一致时
// 不进提交。验证码输入框要发过码才出现，它的自动填充与格式化在文件末尾连
// 进程内假服务端的那一组里核对。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/account_login_form.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/theme_preference_controller.dart';
import 'package:zhixin/ui/zhixin_segmented.dart';

import '../support/app_scope_teardown.dart';
import '../support/fake_server.dart';
import '../support/sync_rig.dart';
import '../support/telemetry.dart';

/// 表单读 `context.zhixin` 与 Forui 的控件，宿主与真实界面用同一份主题。
Widget _host(Widget child) => forui.FTheme(
  data: zhixinForuiTheme,
  child: MaterialApp(
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: const [
      ...GlobalMaterialLocalizations.delegates,
      forui.FLocalizations.delegate,
    ],
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    ),
  ),
);

/// 表单顶部的分段；表单内部用的是私有枚举，按组件类型找整条。
Finder _segment(String label) => find.descendant(
  of: find.byWidgetPredicate((widget) => widget is ZhixinSegmented),
  matching: find.text(label),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('分段切换登录与注册，注册多一个确认密码，忘记密码只在登录形态出现', (tester) async {
    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();

    expect(find.text('确认密码'), findsNothing);
    expect(find.widgetWithText(forui.FButton, '登录'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '忘记密码'), findsOneWidget);

    await tester.tap(_segment('注册'));
    await tester.pumpAndSettle();

    expect(find.text('确认密码'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '注册'), findsOneWidget);
    expect(
      find.widgetWithText(forui.FButton, '发送验证码'),
      findsOneWidget,
      reason: '注册要先发验证码，第二步才出现验证码输入框',
    );
    expect(find.text('邮件里的六位验证码'), findsNothing);
    expect(
      find.widgetWithText(forui.FButton, '忘记密码'),
      findsNothing,
      reason: '注册时还没有密码可忘',
    );
    expect(find.textContaining('内测期间只接受学校邮箱'), findsOneWidget);

    await tester.tap(_segment('登录'));
    await tester.pumpAndSettle();

    expect(find.text('确认密码'), findsNothing);
    expect(find.widgetWithText(forui.FButton, '登录'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '忘记密码'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '发送验证码'), findsNothing);
  });

  testWidgets('密码与确认密码默认隐藏，右侧按钮可以切换明文', (tester) async {
    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();
    await tester.tap(_segment('注册'));
    await tester.pumpAndSettle();

    final fields = find.byType(EditableText);
    bool obscure(int index) =>
        tester.widget<EditableText>(fields.at(index)).obscureText;
    expect(obscure(1), isTrue, reason: '密码默认隐藏');
    expect(obscure(2), isTrue, reason: '确认密码默认隐藏');

    // 明文切换是字段右侧自带的眼睛图标，两颗密码框各一个。
    expect(find.byIcon(FLucideIcons.eye), findsNWidgets(2));
    await tester.tap(find.byIcon(FLucideIcons.eye).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(FLucideIcons.eye));
    await tester.pumpAndSettle();
    expect(obscure(1), isFalse, reason: '切换之后显示明文');
    expect(obscure(2), isFalse, reason: '确认密码同样可以切换明文');
  });

  testWidgets('注册时两次密码不一致在提交之前说明，切回登录之后说明消失', (tester) async {
    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();

    await tester.tap(_segment('注册'));
    await tester.pumpAndSettle();
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(1), 'password123');
    await tester.enterText(fields.at(2), 'password124');
    await tester.tap(find.widgetWithText(forui.FButton, '注册'));
    await tester.pump();

    expect(
      find.text('两次输入的密码不一致'),
      findsOneWidget,
      reason: '两次输入不一致时不提交，先在表单里说明',
    );

    await tester.tap(_segment('登录'));
    await tester.pumpAndSettle();
    expect(find.text('两次输入的密码不一致'), findsNothing, reason: '切回登录之后上一条注册的说明不再成立');
  });

  testWidgets('注册没有填验证码时在提交之前说明', (tester) async {
    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();

    await tester.tap(_segment('注册'));
    await tester.pumpAndSettle();
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(1), 'password123');
    await tester.enterText(fields.at(2), 'password123');
    await tester.tap(find.widgetWithText(forui.FButton, '注册'));
    await tester.pump(const Duration(seconds: 1));

    expect(
      find.textContaining('发送验证码'),
      findsWidgets,
      reason: '没有验证码时不提交，先说明要先发码',
    );
  });

  testWidgets('登录可以改用邮箱验证码，不填邮箱时先提示再发码', (tester) async {
    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();

    expect(find.text('密码'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '用邮箱验证码登录'));
    await tester.pumpAndSettle();

    expect(find.text('密码'), findsNothing, reason: '验证码登录不输入密码');
    expect(find.widgetWithText(forui.FButton, '登录'), findsNothing);
    expect(
      find.widgetWithText(forui.FButton, '发送验证码'),
      findsOneWidget,
      reason: '还没发码时主按钮就是发码',
    );
    expect(find.text('邮件里的六位验证码'), findsNothing, reason: '发出之后才出现验证码输入框');

    identifier.clear();
    await tester.tap(find.widgetWithText(forui.FButton, '发送验证码'));
    await tester.pump();
    expect(find.text('先填写登录用的邮箱'), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '改用密码登录'));
    await tester.pumpAndSettle();
    expect(find.text('密码'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '登录'), findsOneWidget);
    expect(find.text('先填写登录用的邮箱'), findsNothing, reason: '切回密码登录之后上一条说明不再成立');
  });

  testWidgets('窄屏与放大文字下登录与注册两种形态都不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(_segment('注册'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  // 验证码输入框要真的发出过验证码才出现，所以这一组把表单放进完整的应用根里，
  // 连进程内的假服务端；上面的用例仍只覆盖不联网的形态切换与本地校验。
  group('验证码登录的验证码输入框', () {
    late Directory directory;
    late FakeServer server;
    late Map<String, String> secrets;
    AppScopeState? scope;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('zhixin-login-form-');
      await disableTelemetryForTests(directory.path);
      secrets = {};
      server = FakeServer();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => directory.path,
      );
      // 会话写在安全存储里：应用根装配与账号服务都要读得回来。
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async {
          final args = (call.arguments as Map?)?.cast<String, Object?>() ?? {};
          final key = args['key'] as String?;
          switch (call.method) {
            case 'write':
              secrets[key!] = args['value']! as String;
              return null;
            case 'read':
              return secrets[key];
            case 'delete':
              secrets.remove(key);
              return null;
            case 'containsKey':
              return secrets.containsKey(key);
            case 'readAll':
              return secrets;
            case 'deleteAll':
              secrets.clear();
              return null;
          }
          return null;
        },
      );
    });

    tearDown(() async {
      await closeAppScope(scope, directory);
      scope = null;
    });

    /// 把表单装进应用根里；发码走应用根装配出来的账号服务与假服务端。
    Future<void> pumpForm(
      WidgetTester tester,
      TextEditingController identifier,
    ) async {
      tester.view.physicalSize = const Size(390, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          forui.FTheme(
            data: zhixinForuiTheme,
            child: MaterialApp(
              locale: const Locale('zh', 'CN'),
              supportedLocales: const [Locale('zh', 'CN')],
              localizationsDelegates: const [
                ...GlobalMaterialLocalizations.delegates,
                forui.FLocalizations.delegate,
              ],
              builder: (context, child) => AppScope(
                themeAccent: ThemePreferenceController.accent(),
                themeMode: ThemePreferenceController.mode(),
                serverClientFactory: (baseUrl) =>
                    ServerClient(baseUrl: baseUrl, httpClient: server.client),
                child: child!,
              ),
              home: Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: AccountLoginForm(
                    identifier: identifier,
                    onForgotPassword: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        scope = tester.state<AppScopeState>(find.byType(AppScope));
        await scope!.ready;
      });
      await tester.pump();
    }

    /// 推进真实时间与帧，直到界面上出现某个东西。
    Future<void> waitFor(
      WidgetTester tester,
      Finder finder, {
      int rounds = 150,
    }) async {
      for (var round = 0; round < rounds; round++) {
        await tester.runAsync(() async {
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        if (finder.evaluate().isNotEmpty) return;
      }
      fail('等待界面出现超时：$finder');
    }

    testWidgets('验证码输入框从邮件自动填充、只收数字并截到六位', (tester) async {
      const email = 'code-format@example.com';
      final identifier = TextEditingController();
      addTearDown(identifier.dispose);
      await pumpForm(tester, identifier);
      await waitFor(tester, find.widgetWithText(forui.FButton, '用邮箱验证码登录'));
      // 假服务端上先有账号：注册走另一个客户端，应用本身仍然是未登录状态。
      await tester.runAsync(() async {
        final other = ServerClient(
          baseUrl: 'http://server.test',
          httpClient: server.client,
        );
        await other.register(
          identifier: email,
          password: syncTestPassword,
          code: '123456',
        );
        other.dispose();
      });
      await tester.tap(find.widgetWithText(forui.FButton, '用邮箱验证码登录'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).at(0), email);
      await tester.tap(find.widgetWithText(forui.FButton, '发送验证码'));
      await waitFor(tester, find.textContaining('验证码已经发到'));

      final codeField = tester.widget<forui.FTextField>(
        find.widgetWithText(forui.FTextField, '邮件里的六位验证码'),
      );
      expect(codeField.autofillHints, const [
        AutofillHints.oneTimeCode,
      ], reason: '验证码登录的输入框要支持一次性验证码自动填充');
      expect(
        codeField.inputFormatters,
        hasLength(2),
        reason: '两个格式化器分别是只收数字与限制六位',
      );
      expect(
        codeField.inputFormatters!.first,
        isA<FilteringTextInputFormatter>(),
      );
      expect(
        codeField.inputFormatters!.last,
        isA<LengthLimitingTextInputFormatter>(),
      );

      // 行为上再验一次：混进字母并多出两位之后只剩前六位数字。
      await tester.enterText(
        find.widgetWithText(forui.FTextField, '邮件里的六位验证码'),
        '12a34567',
      );
      await tester.pump();
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).at(1))
            .controller
            .text,
        '123456',
      );
      expect(tester.takeException(), isNull);
    });
  });
}

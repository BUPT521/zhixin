// 登录与注册表单的形态切换与提交前校验：登录是主形态，注册走底部的文字链，
// 主按钮始终是“登录”或“注册”，“获取验证码”在验证码输入框旁边。验证码输入框
// 用假服务端的那一组核对自动填充与格式化。

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/user_format_exception.dart';
import 'package:zhixin/ui/features/account_dialogs.dart';
import 'package:zhixin/ui/features/account_login_form.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';

import '../support/fake_server.dart';
import 'workspace_support.dart';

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

/// 从登录形态切到注册形态，回来走“已经有账号？返回登录”。
Future<void> _openRegister(WidgetTester tester) async {
  await tester.tap(find.text('还没有账号？注册'));
  await tester.pumpAndSettle();
}

Future<void> _backToLogin(WidgetTester tester) async {
  await tester.tap(find.text('已经有账号？返回登录'));
  await tester.pumpAndSettle();
}

void main() {
  registerWorkspaceTests();

  testWidgets('核对服务地址和显示失败说明时两个按钮都留在原位', (tester) async {
    final pending = Completer<void>();
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (context) => forui.FButton(
            onPress: () => editZhixinServerAddress(
              context,
              serverBaseUrl: 'https://example.com',
              onSave: (_) => pending.future,
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final cancel = find.widgetWithText(forui.FButton, '取消');
    final save = find.widgetWithText(forui.FButton, '保存地址');
    final before = tester.getRect(save);
    final cancelBefore = tester.getRect(cancel);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(tester.getRect(cancel), cancelBefore);
    expect(tester.widget<forui.FButton>(cancel).onPress, isNull);
    expect(tester.getRect(find.widgetWithText(forui.FButton, '正在核对')), before);
    pending.completeError(const UserFormatException('请核对地址'));
    await tester.pumpAndSettle();
    expect(find.text('请核对地址'), findsOneWidget);
    expect(tester.getRect(cancel), cancelBefore);
    expect(tester.getRect(save), before);
  });

  testWidgets('登录是主形态，注册走底部文字链，注册多一个确认密码', (tester) async {
    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();

    expect(find.text('确认密码'), findsNothing);
    expect(find.widgetWithText(forui.FButton, '登录'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '忘记密码'), findsOneWidget);
    expect(find.text('还没有账号？注册'), findsOneWidget);
    expect(find.text('已经有账号？返回登录'), findsNothing);
    expect(
      tester.getSize(find.widgetWithText(forui.FButton, '还没有账号？注册')).height,
      greaterThanOrEqualTo(44),
    );

    await _openRegister(tester);

    expect(find.text('确认密码'), findsOneWidget);
    expect(find.textContaining('请先注册，再用验证码登录'), findsNothing);
    final fields = find.byType(InputDecorator);
    expect(fields, findsNWidgets(4));
    for (final field in fields.evaluate()) {
      expect(field.size!.height, 48);
    }
    for (final input in tester.widgetList<EditableText>(
      find.byType(EditableText),
    )) {
      expect(input.style.fontSize, 15);
    }
    expect(find.widgetWithText(forui.FButton, '注册'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '获取验证码'), findsOneWidget);
    expect(find.text('邮件里的六位验证码'), findsOneWidget);
    expect(
      find.widgetWithText(forui.FButton, '忘记密码'),
      findsNothing,
      reason: '注册时还没有密码可忘',
    );
    expect(find.text('已经有账号？返回登录'), findsOneWidget);
    expect(find.text('还没有账号？注册'), findsNothing);
    expect(
      tester.getSize(find.widgetWithText(forui.FButton, '已经有账号？返回登录')).height,
      greaterThanOrEqualTo(44),
    );

    await _backToLogin(tester);

    expect(find.text('确认密码'), findsNothing);
    expect(find.widgetWithText(forui.FButton, '登录'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '忘记密码'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '获取验证码'), findsNothing);
  });

  testWidgets('密码与确认密码默认隐藏，右侧按钮可以切换明文', (tester) async {
    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();
    await _openRegister(tester);

    // 注册形态里的输入框依次是邮箱、验证码、密码、确认密码。
    final fields = find.byType(EditableText);
    bool obscure(int index) =>
        tester.widget<EditableText>(fields.at(index)).obscureText;
    expect(obscure(2), isTrue, reason: '密码默认隐藏');
    expect(obscure(3), isTrue, reason: '确认密码默认隐藏');

    // 明文切换是字段右侧自带的眼睛图标，两颗密码框各一个。
    expect(find.byIcon(FLucideIcons.eye), findsNWidgets(2));
    final toggle = find.ancestor(
      of: find.byIcon(FLucideIcons.eye).first,
      matching: find.byType(forui.FButton),
    );
    final hit = tester.getRect(toggle);
    expect(hit.shortestSide, greaterThanOrEqualTo(44));
    await tester.tapAt(hit.centerLeft + const Offset(1, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(FLucideIcons.eye));
    await tester.pumpAndSettle();
    expect(obscure(2), isFalse, reason: '切换之后显示明文');
    expect(obscure(3), isFalse, reason: '确认密码同样可以切换明文');
  });

  testWidgets('注册时两次密码不一致在提交之前说明，切回登录之后说明消失', (tester) async {
    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();

    await _openRegister(tester);
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(2), 'password123');
    await tester.enterText(fields.at(3), 'password124');
    await tester.pumpAndSettle();
    final button = find.widgetWithText(forui.FButton, '注册');
    final before = tester.getRect(button);
    await tester.tap(find.widgetWithText(forui.FButton, '注册'));
    await tester.pumpAndSettle();

    expect(tester.getRect(button), before);
    expect(
      find.text('两次输入的密码不一致'),
      findsOneWidget,
      reason: '两次输入不一致时不提交，先写在确认密码一栏',
    );

    await _backToLogin(tester);
    expect(find.text('两次输入的密码不一致'), findsNothing, reason: '切回登录之后上一条注册的说明不再成立');
  });

  testWidgets('修改注册密码使其与确认密码一致时立即清除不一致提示', (tester) async {
    final identifier = TextEditingController(text: 'student@example.com');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(_host(AccountLoginForm(identifier: identifier)));
    await tester.pumpAndSettle();
    await _openRegister(tester);

    final fields = find.byType(EditableText);
    final mismatch = find.text('两次输入的密码不一致');
    await tester.enterText(fields.at(2), 'password123');
    await tester.enterText(fields.at(3), 'password124');
    await tester.tap(find.widgetWithText(forui.FButton, '注册'));
    await tester.pumpAndSettle();
    expect(mismatch, findsOneWidget);

    await tester.enterText(fields.at(2), 'password12');
    await tester.pumpAndSettle();
    expect(mismatch, findsOneWidget);
    await tester.enterText(fields.at(2), 'password124');
    await tester.pumpAndSettle();
    expect(mismatch, findsNothing);
    await tester.tap(find.widgetWithText(forui.FButton, '注册'));
    await tester.pumpAndSettle();
    expect(find.textContaining('先点“获取验证码”'), findsOneWidget);
  });

  testWidgets('注册没有填验证码时在提交之前说明写在验证码一栏', (tester) async {
    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();

    await _openRegister(tester);
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(2), 'password123');
    await tester.enterText(fields.at(3), 'password123');
    await tester.tap(find.widgetWithText(forui.FButton, '注册'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('先点“获取验证码”'),
      findsOneWidget,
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
    expect(find.textContaining('请先注册，再用验证码登录'), findsNothing);
    expect(find.textContaining('10 分钟内有效，未收到请查垃圾邮件'), findsNothing);
    expect(find.widgetWithText(forui.FButton, '忘记密码'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '登录'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '获取验证码'), findsOneWidget);
    expect(find.text('邮件里的六位验证码'), findsOneWidget);

    identifier.clear();
    await tester.tap(find.widgetWithText(forui.FButton, '获取验证码'));
    await tester.pumpAndSettle();
    expect(find.text('先填写登录用的邮箱'), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '改用密码登录'));
    await tester.pumpAndSettle();
    expect(find.text('密码'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '登录'), findsOneWidget);
    expect(find.text('先填写登录用的邮箱'), findsNothing, reason: '切回密码登录之后上一条说明不再成立');
  });

  testWidgets('表单底部以文字链给出两份文件，点开走调用方给的入口', (tester) async {
    final identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
    var terms = 0;
    var privacy = 0;
    await tester.pumpWidget(
      _host(
        AccountLoginForm(
          identifier: identifier,
          onForgotPassword: () {},
          onOpenTerms: () => terms += 1,
          onOpenPrivacy: () => privacy += 1,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('登录即表示同意'), findsOneWidget);
    expect(find.text('《用户须知》'), findsOneWidget);
    expect(find.text('《隐私政策》'), findsOneWidget);

    await tester.tap(find.text('《用户须知》'));
    await tester.tap(find.text('《隐私政策》'));
    expect(terms, 1);
    expect(privacy, 1);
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

    await _openRegister(tester);
    expect(tester.takeException(), isNull);
  });

  // 验证码要真的发出过才会出现提示与冷却，所以这一组把表单放进完整的应用根里，
  // 连进程内的假服务端；上面的用例仍只覆盖不联网的形态切换与本地校验。
  group('验证码登录的验证码输入框', () {
    late FakeServer server;
    late Map<String, String> secrets;

    setUp(() async {
      secrets = {};
      server = FakeServer();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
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
          password: 'password123',
          code: '123456',
        );
        other.dispose();
      });
      await tester.tap(find.widgetWithText(forui.FButton, '用邮箱验证码登录'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).at(0), email);
      await tester.tap(find.widgetWithText(forui.FButton, '获取验证码'));
      await waitFor(tester, find.textContaining('请查收'));
      expect(find.textContaining('10 分钟内有效，未收到请查垃圾邮件'), findsOneWidget);
      expect(find.textContaining('请先注册，再用验证码登录'), findsNothing);
      expect(
        find.textContaining('秒后重发'),
        findsOneWidget,
        reason: '发出验证码之后按服务端冷却时间禁用重发并显示还要等多久',
      );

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

// 登录与注册表单的形态切换与提交前校验：两种操作共用一张表单，顶部的分段
// 决定当前是哪一种，主按钮只有一颗；注册多一个确认密码，两次输入不一致时
// 不进提交。

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/account_login_form.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/zhixin_segmented.dart';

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
}

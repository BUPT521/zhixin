// 登录与注册表单在提交之前的本地校验与回车顺序：校验问题写回出问题的那一栏，
// 改动之后当场消失；邮箱、验证码、密码三栏的回车把焦点交给下一栏，最后一栏的
// 回车直接提交。这一段不连服务端，核对的是请求发出之前表单自己的行为。

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/account_login_form.dart';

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

void main() {
  registerWorkspaceTests();

  late TextEditingController identifier;

  setUp(() {
    identifier = TextEditingController(text: 'student@bupt.cn');
    addTearDown(identifier.dispose);
  });

  /// 装上登录形态的表单；两种形态与找回密码入口都由调用方给。
  Future<void> pumpForm(WidgetTester tester) async {
    await tester.pumpWidget(
      _host(AccountLoginForm(identifier: identifier, onForgotPassword: () {})),
    );
    await tester.pumpAndSettle();
  }

  Finder fields() => find.byType(EditableText);

  /// 某一栏现在有没有焦点；输入框里的 EditableText 带同一个节点。
  bool focused(WidgetTester tester, int index) =>
      tester.widget<EditableText>(fields().at(index)).focusNode.hasFocus;

  /// 点开某一栏之后按一次回车，走的是该字段自己的 `onSubmitted`。
  Future<void> submitIn(WidgetTester tester, int index) async {
    await tester.tap(fields().at(index));
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  Future<void> tapButton(WidgetTester tester, String label) async {
    final button = find.widgetWithText(forui.FButton, label);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('登录时密码过短、注册时验证码不是六位数字，问题写回各自一栏', (tester) async {
    await pumpForm(tester);

    await tester.enterText(fields().at(1), '1234567');
    await tester.pump();
    await tapButton(tester, '登录');
    expect(find.text('密码至少 8 位'), findsOneWidget, reason: '密码问题写在密码一栏，不堆到表单底部');
    expect(find.text('先填写邮箱'), findsNothing);

    // 改动密码之后这条问题不再成立，当场消失。
    await tester.enterText(fields().at(1), 'password123');
    await tester.pumpAndSettle();
    expect(find.text('密码至少 8 位'), findsNothing);

    await tester.tap(find.text('还没有账号？注册'));
    await tester.pumpAndSettle();
    // 注册形态里的输入框依次是邮箱、验证码、密码、确认密码。
    await tester.enterText(fields().at(2), 'password123');
    await tester.enterText(fields().at(3), 'password123');
    await tester.enterText(fields().at(1), '12a');
    await tester.pump();
    await tapButton(tester, '注册');
    expect(find.text('验证码是邮件里的六位数字'), findsOneWidget, reason: '验证码问题写在验证码一栏');

    await tester.enterText(fields().at(1), '123456');
    await tester.pumpAndSettle();
    expect(find.text('验证码是邮件里的六位数字'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('验证码登录形态先校验邮箱再校验验证码', (tester) async {
    await pumpForm(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '用邮箱验证码登录'));
    await tester.pumpAndSettle();

    identifier.clear();
    await tester.pump();
    await tapButton(tester, '登录');
    expect(find.text('先填写登录用的邮箱'), findsOneWidget);

    await tester.enterText(fields().at(0), 'student@bupt.cn');
    await tester.pumpAndSettle();
    expect(find.text('先填写登录用的邮箱'), findsNothing, reason: '改过邮箱之后上一条问题消失');

    await tapButton(tester, '登录');
    expect(
      find.text('先点“获取验证码”，再把邮件里的六位数字填进来'),
      findsOneWidget,
      reason: '验证码登录没有填码时不提交',
    );

    await tester.enterText(fields().at(1), '12');
    await tester.pumpAndSettle();
    expect(find.text('先点“获取验证码”，再把邮件里的六位数字填进来'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('邮箱与密码回车交给下一栏，确认密码回车直接提交', (tester) async {
    await pumpForm(tester);

    // 密码登录：邮箱回车落到密码一栏。
    await submitIn(tester, 0);
    expect(focused(tester, 1), isTrue, reason: '邮箱回车把焦点交给密码');

    await tester.tap(find.text('还没有账号？注册'));
    await tester.pumpAndSettle();
    // 注册形态：邮箱回车落到验证码，验证码回车落到密码，密码回车落到确认密码，
    // 确认密码回车直接提交。
    await submitIn(tester, 0);
    expect(focused(tester, 1), isTrue);
    await submitIn(tester, 1);
    expect(focused(tester, 2), isTrue);
    await submitIn(tester, 2);
    expect(focused(tester, 3), isTrue);

    await tester.enterText(fields().at(2), 'password123');
    await tester.enterText(fields().at(3), 'password124');
    await tester.pump();
    await submitIn(tester, 3);
    expect(find.text('两次输入的密码不一致'), findsOneWidget, reason: '最后一栏的回车等于点主按钮');

    // 改动确认密码之后这条问题不再成立，当场消失。
    await tester.enterText(fields().at(3), 'password123');
    await tester.pumpAndSettle();
    expect(find.text('两次输入的密码不一致'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('验证码登录里邮箱回车落到验证码，验证码回车直接提交', (tester) async {
    await pumpForm(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '用邮箱验证码登录'));
    await tester.pumpAndSettle();

    await submitIn(tester, 0);
    expect(focused(tester, 1), isTrue, reason: '验证码登录的下一栏是验证码');

    await submitIn(tester, 1);
    expect(
      find.text('先点“获取验证码”，再把邮件里的六位数字填进来'),
      findsOneWidget,
      reason: '验证码回车直接提交，没有填码时给出验证码一栏的说明',
    );
    expect(tester.takeException(), isNull);
  });
}

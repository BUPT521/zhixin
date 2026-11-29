import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/buddy_flows.dart';
import 'package:zhixin/ui/theme.dart';

Widget wrap(Widget child) {
  return MaterialApp(
    theme: zhixinTheme,
    // 按钮是 Forui 的 FButton，它要求上层有 FTheme。
    builder: (context, child) =>
        forui.FTheme(data: zhixinForuiTheme, child: child!),
    home: Scaffold(body: child),
  );
}

void main() {
  testWidgets('缺登录的失败只给登录入口，不给模型设置', (tester) async {
    var signIn = 0;
    var settings = 0;
    await tester.pumpWidget(
      wrap(
        ModelRecoveryButtons(
          signedIn: true,
          loginRequired: true,
          primaryLabel: '用模型重新回答',
          onPrimary: () {},
          onSignIn: () => signIn += 1,
          onOpenSettings: () => settings += 1,
        ),
      ),
    );

    expect(find.text('登录后使用模型'), findsOneWidget);
    expect(find.text('用模型重新回答'), findsNothing);
    expect(find.text('模型设置'), findsNothing);

    await tester.tap(find.text('登录后使用模型'));
    await tester.pumpAndSettle();
    expect(signIn, 1);
    expect(settings, 0);
  });

  testWidgets('其他失败保留重新回答与模型设置', (tester) async {
    var retried = 0;
    var settings = 0;
    await tester.pumpWidget(
      wrap(
        ModelRecoveryButtons(
          signedIn: true,
          primaryLabel: '重试这次回答',
          onPrimary: () => retried += 1,
          onSignIn: () {},
          onOpenSettings: () => settings += 1,
        ),
      ),
    );

    expect(find.text('重试这次回答'), findsOneWidget);
    expect(find.text('模型设置'), findsOneWidget);
    expect(find.text('登录后使用模型'), findsNothing);

    await tester.tap(find.text('模型设置'));
    await tester.pumpAndSettle();
    expect(settings, 1);
    expect(retried, 0);
  });
}

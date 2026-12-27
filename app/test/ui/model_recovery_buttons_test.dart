import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/shared/buddy_flows.dart';
import 'package:zhixin/ui/design/theme.dart';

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
  testWidgets('未登录时只有登录，返回后只留重试，不会自动发送', (tester) async {
    var signIn = 0;
    var retried = 0;
    Widget buttons(bool signedIn) => wrap(
      ModelRecoveryButtons(
        signedIn: signedIn,
        loginRequired: true,
        primaryLabel: '重试这次回答',
        onPrimary: () => retried += 1,
        onSignIn: () => signIn += 1,
      ),
    );

    await tester.pumpWidget(buttons(false));
    expect(find.text('重试这次回答'), findsNothing);
    expect(find.text('模型设置'), findsNothing);
    await tester.tap(find.text('登录后继续使用'));
    await tester.pumpAndSettle();
    expect(signIn, 1);
    await tester.pumpWidget(buttons(true));
    expect(find.text('登录后继续使用'), findsNothing);
    expect(retried, 0);
    await tester.tap(find.text('重试这次回答'));
    await tester.pumpAndSettle();
    expect(retried, 1);
  });

  testWidgets('其他失败只保留重新回答，模型配置不再进回答下方', (tester) async {
    var retried = 0;
    await tester.pumpWidget(
      wrap(
        ModelRecoveryButtons(
          signedIn: true,
          primaryLabel: '重试这次回答',
          onPrimary: () => retried += 1,
          onSignIn: () {},
        ),
      ),
    );

    expect(find.text('重试这次回答'), findsOneWidget);
    expect(find.text('登录后继续使用'), findsNothing);
    expect(find.text('模型设置'), findsNothing);

    await tester.tap(find.text('重试这次回答'));
    await tester.pumpAndSettle();
    expect(retried, 1);
  });

  testWidgets('额度用完且可以买积分时额外给购买入口，其余失败没有这一项', (tester) async {
    var purchased = 0;
    await tester.pumpWidget(
      wrap(
        ModelRecoveryButtons(
          signedIn: true,
          primaryLabel: '重试这次回答',
          onPrimary: () {},
          onSignIn: () {},
          onPurchasePoints: () => purchased += 1,
        ),
      ),
    );
    expect(find.text('购买积分'), findsOneWidget);
    await tester.tap(find.text('购买积分'));
    await tester.pumpAndSettle();
    expect(purchased, 1);

    await tester.pumpWidget(
      wrap(
        ModelRecoveryButtons(
          signedIn: true,
          primaryLabel: '重试这次回答',
          onPrimary: () {},
          onSignIn: () {},
        ),
      ),
    );
    expect(find.text('购买积分'), findsNothing);
  });
}

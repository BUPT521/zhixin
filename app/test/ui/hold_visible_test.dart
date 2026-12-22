import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';

/// 加载指示最短显示时长的用例（ADR-0164）。
///
/// 这些用例只核对停留时间：一次几十毫秒的等待不应该让指示只闪一下，一次本来就
/// 长的等待收起时也不再额外等一档。
void main() {
  Widget host(Widget child) => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      home: Scaffold(body: Center(child: child)),
    ),
  );

  Widget probe({required bool visible}) => HoldVisible(
    visible: visible,
    builder: (context, shown) => Text(shown ? '忙' : '闲'),
  );

  testWidgets('刚出现的加载指示停满最短时长再收起', (tester) async {
    await tester.pumpWidget(host(probe(visible: true)));
    expect(find.text('忙'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(host(probe(visible: false)));
    expect(find.text('忙'), findsOneWidget, reason: '还没停满最短显示时长');

    await tester.pump(const ZhixinMotion().loadingHold);
    expect(find.text('闲'), findsOneWidget);
  });

  testWidgets('显示本来就超过最短时长时，收起不等额外的一档', (tester) async {
    await tester.pumpWidget(host(probe(visible: true)));
    await tester.pump(const ZhixinMotion().loadingHold);

    await tester.pumpWidget(host(probe(visible: false)));
    expect(find.text('闲'), findsOneWidget);
  });

  testWidgets('停留期间又忙起来，指示保持显示，不闪第二次', (tester) async {
    await tester.pumpWidget(host(probe(visible: true)));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.pumpWidget(host(probe(visible: false)));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pumpWidget(host(probe(visible: true)));

    // 原先那一枚停留定时器到点时不收起：这一刻调用方还是要显示。
    await tester.pump(const ZhixinMotion().loadingHold);
    expect(find.text('忙'), findsOneWidget);

    await tester.pumpWidget(host(probe(visible: false)));
    expect(find.text('闲'), findsOneWidget);
  });

  testWidgets('一开始就不显示时什么都不占', (tester) async {
    await tester.pumpWidget(host(probe(visible: false)));
    expect(find.text('闲'), findsOneWidget);
    await tester.pumpWidget(host(probe(visible: true)));
    expect(find.text('忙'), findsOneWidget);
  });
}

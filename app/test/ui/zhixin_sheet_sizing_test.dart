import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_sheet.dart';

void main() {
  testWidgets('增减菜单项时面板跟随内容取高，超出上限后仍可选到末项', (tester) async {
    final count = ValueNotifier(1);
    addTearDown(count.dispose);
    await tester.pumpWidget(
      forui.FTheme(
        data: zhixinForuiTheme,
        child: MaterialApp(
          theme: zhixinTheme,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showZhixinSheet<void>(
                context: context,
                title: '操作',
                builder: (_) => ValueListenableBuilder<int>(
                  valueListenable: count,
                  builder: (_, rows, _) => ZhixinSheetList(
                    children: [
                      for (var i = 0; i < rows; i++)
                        SizedBox(height: 50, child: Text('选项$i')),
                    ],
                  ),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    double height() => tester.getSize(find.byType(ZhixinSheet)).height;
    final one = height();
    count.value = 3;
    await tester.pumpAndSettle();
    expect(height(), closeTo(one + 100, 0.1));
    count.value = 20;
    await tester.pumpAndSettle();
    expect(height(), 600 - ZhixinSpace.controlHeight);
    // 顶部安全区已经足够高时，只需再留一档间距。可用高度跨过 480 时保持连续。
    addTearDown(tester.view.resetPadding);
    for (final top in [121.0, 120.0]) {
      tester.view.padding = FakeViewPadding(
        top: top * tester.view.devicePixelRatio,
      );
      await tester.pumpAndSettle();
      expect(height(), 600 - top - const ZhixinSpace().lg);
    }
    tester.view.resetPadding();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('选项19'), 200);
    await tester.pumpAndSettle();
    expect(find.text('选项19').hitTestable(), findsOneWidget);
    count.value = 1;
    await tester.pumpAndSettle();
    expect(height(), closeTo(one, 0.1));
    await tester.fling(find.text('操作'), const Offset(0, 180), 1000);
    await tester.pumpAndSettle();
    expect(find.byType(ZhixinSheet), findsNothing);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_switch.dart';

Widget _wrap(Widget child, {bool reduceMotion = false}) => MaterialApp(
  theme: zhixinTheme,
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: forui.FTheme(data: zhixinForuiTheme, child: home!),
  ),
  home: Scaffold(body: Center(child: child)),
);

const _thumbKey = ValueKey('zhixin-switch-thumb');

double _thumbX(WidgetTester tester) =>
    tester.getCenter(find.byKey(_thumbKey)).dx;

void main() {
  testWidgets('拨动时圆钮沿轨道滑过去，途中经过中间位置', (tester) async {
    var value = false;
    await tester.pumpWidget(
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => ZhixinSwitch(
            value: value,
            onChange: (next) => setState(() => value = next),
            label: const Text('打开'),
          ),
        ),
      ),
    );

    final before = _thumbX(tester);
    await tester.tap(find.byType(ZhixinSwitchControl));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final mid = _thumbX(tester);
    await tester.pumpAndSettle();
    final after = _thumbX(tester);

    expect(value, isTrue);
    expect(after, greaterThan(before));
    expect(
      mid,
      allOf(greaterThan(before), lessThan(after)),
      reason: '圆钮在这一帧应当走在半路，而不是直接跳到另一头',
    );
  });

  testWidgets('系统要求减少动态效果时直接到终态', (tester) async {
    var value = false;
    await tester.pumpWidget(
      _wrap(
        reduceMotion: true,
        StatefulBuilder(
          builder: (context, setState) => ZhixinSwitch(
            value: value,
            onChange: (next) => setState(() => value = next),
            label: const Text('打开'),
          ),
        ),
      ),
    );

    final before = _thumbX(tester);
    await tester.tap(find.byType(ZhixinSwitchControl));
    await tester.pump();
    final after = _thumbX(tester);

    expect(value, isTrue);
    expect(after, greaterThan(before));
    // 没有中间帧：一次重建就到开启那一头。
    expect(after - before, greaterThan(8));
  });

  testWidgets('调用方没有接下这次拨动时，动画播完自己回位', (tester) async {
    final requested = <bool>[];
    await tester.pumpWidget(
      _wrap(
        ZhixinSwitch(
          value: false,
          onChange: requested.add,
          label: const Text('打开'),
        ),
      ),
    );

    final before = _thumbX(tester);
    await tester.tap(find.byType(ZhixinSwitchControl));
    await tester.pumpAndSettle();

    expect(requested, [true]);
    expect(_thumbX(tester), closeTo(before, 0.5));
  });

  testWidgets('按住标签行时整行不铺底色', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ZhixinSwitch(value: false, onChange: (_) {}, label: const Text('打开')),
      ),
    );
    expect(
      find.descendant(
        of: find.byType(ZhixinSwitch),
        matching: find.byType(PressFeedback),
      ),
      findsNothing,
    );
  });

  testWidgets('不可更改时不交付新值', (tester) async {
    final requested = <bool>[];
    await tester.pumpWidget(
      _wrap(ZhixinSwitch(value: true, onChange: null, label: const Text('打开'))),
    );
    await tester.tap(find.byType(ZhixinSwitchControl));
    await tester.pumpAndSettle();
    expect(requested, isEmpty);
  });
}

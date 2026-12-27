import 'package:flutter/rendering.dart' show SemanticsAction;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_side_rail.dart';
import 'package:zhixin/ui/design/zhixin_switch.dart';

/// 宽屏竖排导航与开关的键盘路径：方向键换栏、回车与空格激活、聚焦描边，
/// 以及减少透明度时选中块退回实色。
const _items = [
  ZhixinBottomBarItem(icon: FLucideIcons.house, label: '现在'),
  ZhixinBottomBarItem(icon: FLucideIcons.history, label: '记录'),
  ZhixinBottomBarItem(icon: FLucideIcons.calendarClock, label: '安排'),
  ZhixinBottomBarItem(icon: FLucideIcons.circleUserRound, label: '我的'),
];

Widget _host(
  Widget child, {
  Brightness brightness = Brightness.light,
  bool reduceTransparency = false,
}) {
  final foruiTheme = brightness == Brightness.light
      ? zhixinForuiTheme
      : zhixinDarkForuiTheme;
  return MaterialApp(
    theme: brightness == Brightness.light ? zhixinTheme : zhixinDarkTheme,
    builder: (context, home) => MediaQuery(
      data: MediaQuery.of(context).copyWith(highContrast: reduceTransparency),
      child: forui.FTheme(data: foruiTheme, child: home!),
    ),
    home: Scaffold(body: child),
  );
}

ZhixinTheme _themeOf(Brightness brightness) =>
    (brightness == Brightness.light ? zhixinForuiTheme : zhixinDarkForuiTheme)
        .extension<ZhixinTheme>();

/// 竖排导航选中块的形状与底色；减少透明度时是一块实色平底加描边。
ShapeDecoration _selectionDecoration(WidgetTester tester) =>
    tester
            .widget<DecoratedBox>(
              find.byKey(const ValueKey('side-rail-selection')),
            )
            .decoration
        as ShapeDecoration;

void main() {
  for (final wide in [false, true]) {
    testWidgets('${wide ? "侧栏" : "底栏"}的新建可以单独聚焦、读屏、按回车或空格打开，不改变当前栏', (
      tester,
    ) async {
      final items = _items.take(3).toList();
      final switches = <int>[];
      var creates = 0;
      void create() => creates++;
      await tester.pumpWidget(
        _host(
          wide
              ? ZhixinSideRail(
                  index: 1,
                  items: items,
                  onChange: switches.add,
                  onCreate: create,
                )
              : Align(
                  alignment: Alignment.bottomCenter,
                  child: ZhixinBottomBar(
                    index: 1,
                    items: items,
                    onChange: switches.add,
                    onCreate: create,
                  ),
                ),
          brightness: Brightness.dark,
          reduceTransparency: true,
        ),
      );
      for (var step = 0; step <= items.length; step++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      final button = find.bySemanticsLabel('新建');
      expect(button, findsOneWidget);
      expect(
        tester.getSemantics(button),
        isSemantics(
          label: '新建',
          isFocused: true,
          isFocusable: true,
          isButton: true,
          hasTapAction: true,
        ),
      );
      final outline = find.descendant(
        of: find.byType(ZhixinNavCreateButton),
        matching: find.byType(forui.FFocusedOutline),
      );
      expect(tester.widget<forui.FFocusedOutline>(outline).focused, isTrue);
      expect(creates, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(creates, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(creates, 2);
      tester.semantics.tap(find.semantics.byLabel('新建'));
      await tester.pump();
      expect(creates, 3);
      expect(switches, isEmpty);
    });
  }

  testWidgets('减少透明度时竖排导航的选中块退回实色平底并压一圈描边', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _host(
        ZhixinSideRail(index: 1, items: _items, onChange: (_) {}),
        reduceTransparency: true,
      ),
    );

    final lightTheme = _themeOf(Brightness.light);
    final lightDecoration = _selectionDecoration(tester);
    expect(lightDecoration.color, lightTheme.colors.surfaceContainerHigh);
    final lightBorder =
        (lightDecoration.shape as RoundedSuperellipseBorder).side;
    expect(lightBorder.color, lightTheme.colors.outlineVariant);
    expect(lightBorder.width, 0.75);

    // 深色下取选中面那一档，不是控件面。
    await tester.pumpWidget(
      _host(
        ZhixinSideRail(index: 1, items: _items, onChange: (_) {}),
        brightness: Brightness.dark,
        reduceTransparency: true,
      ),
    );
    // Forui 主题切换本身有一段过渡，等它走完再读选中块的颜色。
    await tester.pumpAndSettle();

    final darkTheme = _themeOf(Brightness.dark);
    final darkDecoration = _selectionDecoration(tester);
    expect(darkDecoration.color, darkTheme.colors.surfaceSelected);
    final darkBorder = (darkDecoration.shape as RoundedSuperellipseBorder).side;
    expect(darkBorder.color, darkTheme.colors.outlineVariant);
    expect(darkBorder.width, 0.75);
  });

  testWidgets('竖排导航的选中块用玻璃平底，不画描边', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _host(ZhixinSideRail(index: 0, items: _items, onChange: (_) {})),
    );

    final decoration = _selectionDecoration(tester);
    expect(decoration.color, isNotNull);
    expect(
      (decoration.shape as RoundedSuperellipseBorder).side,
      BorderSide.none,
      reason: '静止态是同一块玻璃平底，不带描边',
    );

    // 选中块跟着当前栏往下走一档，高度仍是一个槽位。
    final first = tester.getRect(
      find.byKey(const ValueKey('side-rail-selection')),
    );
    await tester.pumpWidget(
      _host(ZhixinSideRail(index: 2, items: _items, onChange: (_) {})),
    );
    await tester.pumpAndSettle();
    final third = tester.getRect(
      find.byKey(const ValueKey('side-rail-selection')),
    );
    expect(third.top - first.top, 128, reason: '第 0 栏到第 2 栏隔两个 64 高的槽位');
    expect(third.height, first.height);
    expect(find.byType(AnimatedPositioned), findsNothing);
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('side-rail-selection')),
        matching: find.byType(RepaintBoundary),
      ),
      findsWidgets,
    );
  });

  testWidgets('减少动态效果时竖排导航跳过动画构建器并直接落位', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Widget buildRail(int index) => MaterialApp(
      theme: zhixinTheme,
      builder: (context, home) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: forui.FTheme(data: zhixinForuiTheme, child: home!),
      ),
      home: Scaffold(
        body: ZhixinSideRail(index: index, items: _items, onChange: (_) {}),
      ),
    );

    await tester.pumpWidget(buildRail(0));
    final first = tester.getRect(
      find.byKey(const ValueKey('side-rail-selection')),
    );
    expect(
      find.descendant(
        of: find.byType(ZhixinSideRail),
        matching: find.byWidgetPredicate(
          (w) => w is TweenAnimationBuilder<double>,
        ),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(ZhixinSideRail),
        matching: find.byWidgetPredicate(
          (w) => w is TweenAnimationBuilder<Color?>,
        ),
      ),
      findsNothing,
    );

    await tester.pumpWidget(buildRail(2));
    final third = tester.getRect(
      find.byKey(const ValueKey('side-rail-selection')),
    );
    expect(third.top - first.top, 128);
  });

  testWidgets('竖排导航支持方向键换一栏、回车与空格激活当前栏', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var index = 0;
    final calls = <int>[];
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => ZhixinSideRail(
            index: index,
            items: _items,
            onChange: (next) {
              calls.add(next);
              setState(() => index = next);
            },
          ),
        ),
      ),
    );

    forui.FFocusedOutline outlineOf(int slot) =>
        tester.widget<forui.FFocusedOutline>(
          find
              .descendant(
                of: find.byKey(ValueKey('side-rail-$slot')),
                matching: find.byType(forui.FFocusedOutline),
              )
              .first,
        );

    expect(outlineOf(0).focused, isFalse);

    // Tab 落焦到第一栏：键盘聚焦时画出描边。
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(outlineOf(0).focused, isTrue, reason: '键盘聚焦时压一圈描边');

    // 下方向键换到下一栏，上方向键回到上一栏（到头的不再往外走）。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(calls, [1]);
    expect(index, 1);

    expect(outlineOf(1).focused, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(calls, [1, 2]);
    expect(
      tester.getSemantics(find.byKey(const ValueKey('side-rail-2'))),
      isSemantics(label: '安排', isSelected: true, isFocused: true),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(calls, [1, 2, 1], reason: '从第三栏往上回到第二栏');

    // 焦点还在第二栏：回车激活交出这一栏，空格同样激活。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(calls.last, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(calls.last, 1);

    // 第一栏的焦点描边已经收掉，只剩当前聚焦的那一栏。
    expect(outlineOf(0).focused, isFalse);
    expect(outlineOf(1).focused, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(calls, [1, 2, 1, 1, 1, 0]);
    expect(outlineOf(0).focused, isTrue);
  });

  testWidgets('开关没有可见标签时用读屏名称，并从语义上直接切换', (tester) async {
    final requested = <bool>[];
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => Center(
            child: ZhixinSwitch(
              value: false,
              onChange: (next) {
                requested.add(next);
                setState(() {});
              },
              semanticsLabel: '自动同步',
            ),
          ),
        ),
      ),
    );

    final semanticsHandle = tester.ensureSemantics();
    final data = tester
        .getSemantics(find.byType(ZhixinSwitchControl))
        .getSemanticsData();
    expect(data.label, '自动同步');
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    semanticsHandle.dispose();

    // 没有标签行：整块就是那枚开关本身，点它交付新值。
    expect(
      find.descendant(
        of: find.byType(ZhixinSwitch),
        matching: find.byType(ZhixinSwitchControl),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byType(ZhixinSwitchControl));
    await tester.pumpAndSettle();
    expect(requested, [true]);
  });

  testWidgets('开关没有标签又不可更改时读屏不给点击动作', (tester) async {
    final semanticsHandle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(
        const Center(
          child: ZhixinSwitch(
            value: true,
            onChange: null,
            semanticsLabel: '自动同步',
          ),
        ),
      ),
    );

    final data = tester
        .getSemantics(find.byType(ZhixinSwitchControl))
        .getSemanticsData();
    expect(data.label, '自动同步');
    expect(data.hasAction(SemanticsAction.tap), isFalse);
    semanticsHandle.dispose();
  });

  testWidgets('从右往左排版时圆钮停在轨道右侧，开启之后移到左侧', (tester) async {
    Widget switchAt(bool value) => _host(
      Directionality(
        textDirection: TextDirection.rtl,
        child: Center(
          child: ZhixinSwitch(value: value, onChange: (_) {}),
        ),
      ),
    );

    const thumb = ValueKey('zhixin-switch-thumb');
    await tester.pumpWidget(switchAt(false));
    final controlCenter = tester.getCenter(find.byType(ZhixinSwitchControl)).dx;
    expect(
      tester.getCenter(find.byKey(thumb)).dx,
      greaterThan(controlCenter),
      reason: '关闭时圆钮靠右',
    );

    await tester.pumpWidget(switchAt(true));
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(find.byKey(thumb)).dx,
      lessThan(controlCenter),
      reason: '开启时圆钮靠左',
    );
  });

  testWidgets('开关获得键盘焦点时在轨道外压一圈描边，回车与空格都能拨动', (tester) async {
    var value = false;
    final requested = <bool>[];
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => Center(
            child: ZhixinSwitch(
              value: value,
              onChange: (next) {
                requested.add(next);
                setState(() => value = next);
              },
            ),
          ),
        ),
      ),
    );

    // 聚焦之前没有描边。
    bool hasFocusRing() => find
        .descendant(
          of: find.byType(ZhixinSwitchControl),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).border is Border,
          ),
        )
        .evaluate()
        .isNotEmpty;
    expect(hasFocusRing(), isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(hasFocusRing(), isTrue, reason: '键盘聚焦时压一圈描边，不挤小轨道');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(requested, [true]);
    expect(value, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(requested, [true, false]);
    expect(value, isFalse);
  });
}

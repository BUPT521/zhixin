import 'dart:math' as math;

import 'package:flutter/rendering.dart' show SemanticsAction;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/zhixin_glass.dart';

void main() {
  const items = [
    ZhixinBottomBarItem(icon: FLucideIcons.house, label: '现在'),
    ZhixinBottomBarItem(icon: FLucideIcons.history, label: '记录'),
    ZhixinBottomBarItem(icon: FLucideIcons.calendarClock, label: '安排'),
    ZhixinBottomBarItem(icon: FLucideIcons.circleUserRound, label: '我的'),
  ];

  Widget buildHarness({
    required ValueNotifier<int> index,
    Brightness brightness = Brightness.light,
    bool disableAnimations = false,
    bool reduceMotion = false,
    bool highContrast = false,
    double textScale = 1.0,
    Size viewportSize = const Size(390, 844),
    EdgeInsets safePadding = EdgeInsets.zero,
    double keyboardHeight = 0,
    VoidCallback? onSameTabTap,
  }) {
    final fTheme = brightness == Brightness.light
        ? zhixinForuiTheme
        : zhixinDarkForuiTheme;
    final mTheme = brightness == Brightness.light
        ? zhixinTheme
        : zhixinDarkTheme;
    return MaterialApp(
      theme: mTheme,
      home: MediaQuery(
        data: MediaQueryData(
          size: viewportSize,
          // 与引擎一致：padding 是 viewPadding 被键盘吃掉之后剩下的那部分，
          // 键盘弹起时底部安全区在 padding 里归零，viewPadding 不动。
          padding: EdgeInsets.fromLTRB(
            safePadding.left,
            safePadding.top,
            safePadding.right,
            math.max(0, safePadding.bottom - keyboardHeight),
          ),
          viewPadding: safePadding,
          viewInsets: EdgeInsets.only(bottom: keyboardHeight),
          disableAnimations: disableAnimations,
          reduceMotion: reduceMotion,
          highContrast: highContrast,
          textScaler: TextScaler.linear(textScale),
        ),
        child: forui.FTheme(
          data: fTheme,
          child: Scaffold(
            // 与首页一致：内容区自己让位，页面不随键盘改变尺寸。
            resizeToAvoidBottomInset: false,
            body: BackdropGroup(
              child: Stack(
                children: [
                  const Positioned.fill(
                    child: ColoredBox(color: Color(0xFFEFF2F8)),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: ValueListenableBuilder<int>(
                      valueListenable: index,
                      builder: (context, current, _) => ZhixinBottomBar(
                        index: current,
                        items: items,
                        onChange: (next) {
                          if (next == index.value) {
                            onSameTabTap?.call();
                          } else {
                            index.value = next;
                          }
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('点击切换底栏、再次点按当前栏触发回调，并渲染毛玻璃背景', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    var sameTabTaps = 0;

    await tester.pumpWidget(
      buildHarness(index: index, onSameTabTap: () => sameTabTaps++),
    );
    expect(find.byType(BackdropFilter), findsOneWidget);

    await tester.tap(find.text('现在'));
    await tester.pumpAndSettle();
    expect(sameTabTaps, 1);
    expect(index.value, 0);

    await tester.tap(find.text('安排'));
    await tester.pumpAndSettle();
    expect(index.value, 2);

    final activeColor = tester
        .widget<Icon>(find.byIcon(FLucideIcons.calendarClock))
        .color;
    final inactiveColor = tester
        .widget<Icon>(find.byIcon(FLucideIcons.house))
        .color;
    expect(activeColor, isNot(inactiveColor));
    expect(tester.takeException(), isNull);
  });

  testWidgets('手指在底栏上横向拖动滑动玻璃胶囊可平滑切换栏目，拖出边界不越界', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(buildHarness(index: index));

    final nowCenter = tester.getCenter(find.text('现在'));
    final planCenter = tester.getCenter(find.text('安排'));
    final gesture = await tester.startGesture(nowCenter);
    await tester.pump();
    // 逐步拖到“安排”上方，期间图标颜色随胶囊靠近实时变化。
    await gesture.moveTo(Offset.lerp(nowCenter, planCenter, 0.5)!);
    await tester.pump(const Duration(milliseconds: 32));
    await gesture.moveTo(planCenter);
    await tester.pump(const Duration(milliseconds: 32));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(index.value, 2, reason: '松手落在“安排”槽位时切换到第 2 栏');

    // 从第 2 栏向右甩动越过末栏边界，松手回弹停在末栏。
    final mineCenter = tester.getCenter(find.text('我的'));
    await tester.dragFrom(
      planCenter,
      Offset((mineCenter.dx - planCenter.dx) + 120, 0),
    );
    await tester.pumpAndSettle();
    expect(index.value, 3);

    // 在首栏再往左划过头不越界。
    index.value = 0;
    await tester.pumpAndSettle();
    await tester.dragFrom(nowCenter, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(index.value, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动态效果或高对比度时退回实色表面，不再使用毛玻璃滤镜', (tester) async {
    final index = ValueNotifier<int>(1);
    addTearDown(index.dispose);

    await tester.pumpWidget(
      buildHarness(
        index: index,
        brightness: Brightness.dark,
        disableAnimations: true,
        highContrast: true,
      ),
    );
    expect(find.byType(BackdropFilter), findsNothing);

    await tester.tap(find.text('我的'));
    await tester.pump();
    expect(index.value, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2.0 倍极限字号缩放与窄屏下悬浮底栏无布局溢出或文字报错', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(
      buildHarness(
        index: index,
        textScale: 2.0,
        viewportSize: const Size(320, 700),
        brightness: Brightness.dark,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FittedBox), findsNWidgets(items.length));
    expect(tester.takeException(), isNull);
  });

  testWidgets('iOS reduceMotion 开关单独开启时同样退回实色并跳过动效', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ValueListenableBuilder<int>(
                valueListenable: index,
                builder: (context, current, _) => ZhixinBottomBar(
                  index: current,
                  items: items,
                  onChange: (next) => index.value = next,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(BackdropFilter), findsNothing);

    await tester.tap(find.text('我的'));
    await tester.pump();
    expect(index.value, 3);
  });

  testWidgets('底栏槽位暴露点击语义，并支持键盘 Tab 焦点与 Enter / Space 激活', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(buildHarness(index: index));

    final semanticsHandle = tester.ensureSemantics();
    final recordSemantics = tester.getSemantics(find.text('记录'));
    expect(
      recordSemantics.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
    );
    semanticsHandle.dispose();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(index.value, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(index.value, 2);
  });

  testWidgets('键盘弹出与收起时底栏停在原处，只被键盘盖住', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    // 手势条占掉一段底部安全区，底栏平时悬在它上方。
    const safePadding = EdgeInsets.only(bottom: 34);

    await tester.pumpWidget(
      buildHarness(index: index, safePadding: safePadding),
    );
    final resting = tester.getRect(find.byType(ZhixinBottomBar));

    await tester.pumpWidget(
      buildHarness(index: index, safePadding: safePadding, keyboardHeight: 336),
    );
    await tester.pump();
    expect(
      tester.getRect(find.byType(ZhixinBottomBar)),
      resting,
      reason: '键盘弹起时底部安全区在 padding 里归零，底栏不能跟着键盘往下沉',
    );

    await tester.pumpWidget(
      buildHarness(index: index, safePadding: safePadding),
    );
    await tester.pump();
    expect(
      tester.getRect(find.byType(ZhixinBottomBar)),
      resting,
      reason: '键盘收起时底栏也不动，位置始终按 viewPadding 算',
    );
  });

  testWidgets('横屏左右安全区缩进避让圆角或挖孔边缘', (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(
      buildHarness(
        index: index,
        viewportSize: const Size(844, 390),
        safePadding: const EdgeInsets.only(left: 44, right: 44, bottom: 21),
      ),
    );

    final glassRect = tester.getRect(find.byType(ZhixinLiquidGlass));
    const space = ZhixinSpace();
    expect(glassRect.left, greaterThanOrEqualTo(44 + space.md));
    expect(glassRect.right, lessThanOrEqualTo(844 - 44 - space.md));
  });

  testWidgets('底栏与槽位取任意高度的胶囊圆角，高于控件高度时两端仍是半圆', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(buildHarness(index: index));

    final glass = tester.widget<ZhixinLiquidGlass>(
      find.byType(ZhixinLiquidGlass),
    );
    final barHeight = tester.getSize(find.byType(ZhixinLiquidGlass)).height;
    expect(glass.borderRadius, kCapsuleRadius, reason: '底栏两端要收成完整半圆');
    expect(
      barHeight,
      greaterThan(ZhixinSpace.controlHeight),
      reason: '底栏比 48 高的控件高一截，取控件圆角会在两侧各留一段直边',
    );
    expect(
      glass.borderRadius.topLeft.x,
      greaterThan(barHeight / 2),
      reason: '圆角要大到由短边折半，高度变化时仍然是胶囊',
    );
  });

  testWidgets('按下槽位不铺底色，图标底下不亮一层', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(buildHarness(index: index));
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('记录')),
    );
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.byType(PressFeedback),
      ),
      findsNothing,
      reason: '按下不换底色，浅色下图标底下不该先亮一下再消失',
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('按住当前栏才抬起胶囊，按别的栏不放大选中块', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(buildHarness(index: index));
    final pill = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.painter.runtimeType.toString() == '_PillFacePainter',
    );
    final rest = tester.getRect(pill);

    // 按住当前栏“现在”：胶囊浮起，尺寸放大。
    final current = await tester.startGesture(
      tester.getCenter(find.text('现在')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getRect(pill).width, greaterThan(rest.width + 1));
    await current.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(pill), rectMoreOrLessEquals(rest, epsilon: 0.01));

    // 按别的栏“记录”：只有切栏，选中块不先长大一下。
    final other = await tester.startGesture(tester.getCenter(find.text('记录')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.getRect(pill),
      rectMoreOrLessEquals(rest, epsilon: 0.01),
      reason: '按别的栏时把选中的那一块放大，看起来像按错了按钮',
    );
    await other.up();
    await tester.pumpAndSettle();
  });

  testWidgets('ZhixinBottomBar.clearanceFor 在常规字号保持 80 并在 2.0x 下覆盖增高底栏', (
    tester,
  ) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(buildHarness(index: index, textScale: 1.0));
    final normalCtx = tester.element(find.byType(ZhixinBottomBar));
    expect(ZhixinBottomBar.clearanceFor(normalCtx), ZhixinBottomBar.clearance);

    await tester.pumpWidget(
      buildHarness(
        index: index,
        textScale: 2.0,
        safePadding: const EdgeInsets.only(bottom: 34),
      ),
    );
    final largeCtx = tester.element(find.byType(ZhixinBottomBar));
    final barHeight = tester.getSize(find.byType(ZhixinBottomBar)).height;
    final clearance = ZhixinBottomBar.clearanceFor(largeCtx);
    expect(clearance, greaterThan(ZhixinBottomBar.clearance));
    expect(barHeight - 34, lessThanOrEqualTo(clearance));
  });
}

import 'dart:math' as math;

import 'package:flutter/rendering.dart' show SemanticsAction;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';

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
    VoidCallback? onCreate,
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
                        onCreate: onCreate,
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

  testWidgets('静息选中胶囊与分段控件同取选中表面底色，浅色白底、深色亮灰', (tester) async {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      final index = ValueNotifier<int>(0);
      addTearDown(index.dispose);
      await tester.pumpWidget(
        buildHarness(index: index, brightness: brightness),
      );
      await tester.pumpAndSettle();
      final decoration =
          tester
                  .widget<DecoratedBox>(
                    find.byKey(const ValueKey('bottom-bar-platter')),
                  )
                  .decoration
              as ShapeDecoration;
      final selected =
          (brightness == Brightness.light
                  ? zhixinForuiTheme
                  : zhixinDarkForuiTheme)
              .extension<ZhixinTheme>()
              .colors
              .surfaceSelected;
      expect(decoration.color, selected, reason: '$brightness 的平底取选中表面色');
      expect(
        decoration.color,
        brightness == Brightness.light
            ? const Color(0xFFFFFFFF)
            : const Color(0xFF343539),
      );
    }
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

  testWidgets('软键盘盖住底栏和新建时不响应点按、键盘与读屏，收起后恢复', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    var creates = 0;
    Widget bar(double height) => buildHarness(
      index: index,
      onCreate: () => creates++,
      keyboardHeight: height,
    );
    await tester.pumpWidget(bar(0));
    final button = find.byKey(const ValueKey('bottom-bar-create'));
    final position = tester.getCenter(button);
    expect(find.semantics.byLabel('新建'), findsOne);
    await tester.pumpWidget(bar(310));
    await tester.pumpAndSettle();
    expect(find.semantics.byLabel('新建'), findsNothing);
    expect(find.semantics.byLabel('记录'), findsNothing);
    await tester.tapAt(position);
    for (var i = 0; i < items.length + 1; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
    }
    expect(creates, 0);
    expect(index.value, 0);
    await tester.pumpWidget(bar(0));
    await tester.pumpAndSettle();
    expect(find.semantics.byLabel('新建'), findsOne);
    await tester.tapAt(position);
    expect(creates, 1);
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

  testWidgets('底栏收小上移，右侧独立的圆形加号与胶囊同高且可点按', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    var creates = 0;

    await tester.pumpWidget(
      buildHarness(index: index, onCreate: () => creates++),
    );
    final bar = tester.getRect(find.byKey(const ValueKey('bottom-bar-glass')));
    final create = find.byKey(const ValueKey('bottom-bar-create'));
    final button = tester.getRect(
      find.descendant(of: create, matching: find.byType(ZhixinLiquidGlass)),
    );
    expect(bar.height, 56, reason: '底栏净高比原来的 62 收小一档');
    expect(
      bar.width,
      closeTo(390 - 2 * 16 - 14 - 54, 0.01),
      reason: '左右留白同为 16，给右侧 54 的圆形按钮与 14 的间隙让出位置',
    );
    expect(bar.bottom, closeTo(844 - 16, 0.01), reason: '无安全区时整条底栏上移');
    expect(
      button.size,
      const Size(54, 54),
      reason: '加号是独立的 54 见方圆形玻璃按钮，比底栏净高略小',
    );
    expect(bar.left, closeTo(16, 0.01));
    expect(button.right, closeTo(390 - 16, 0.01));
    expect(
      bar.left,
      closeTo(390 - button.right, 0.01),
      reason: '胶囊左缘与加号右缘到屏幕两侧的边距相同',
    );
    expect(button.left - bar.right, closeTo(14, 0.01), reason: '加号在胶囊右侧，与胶囊分开');
    expect(button.center.dy, closeTo(bar.center.dy, 0.01), reason: '加号与胶囊垂直居中');

    await tester.tap(create);
    await tester.pump();
    expect(creates, 1);
    expect(index.value, 0, reason: '加号只触发新建，不切换底栏栏目');

    final semantics = tester.ensureSemantics();
    expect(find.bySemanticsLabel('新建'), findsOneWidget);
    semantics.dispose();

    // 有底部手势条时，底栏与加号一起抬到安全区上方更远几像素。
    await tester.pumpWidget(
      buildHarness(
        index: index,
        safePadding: const EdgeInsets.only(bottom: 34),
        onCreate: () => creates++,
      ),
    );
    final raisedBar = tester.getRect(
      find.byKey(const ValueKey('bottom-bar-glass')),
    );
    final raisedButton = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('bottom-bar-create')),
        matching: find.byType(ZhixinLiquidGlass),
      ),
    );
    expect(raisedBar.height, 56);
    expect(raisedBar.bottom, closeTo(844 - 34 - 12, 0.01));
    expect(raisedButton.center.dy, closeTo(raisedBar.center.dy, 0.01));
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

  testWidgets('按住、拖动和点击切栏时选中块只平移，图标与文字保持原位和大小', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);
    await tester.pumpWidget(buildHarness(index: index, onCreate: () {}));
    final pill = find.byKey(const ValueKey('bottom-bar-platter'));
    final rest = tester.getRect(pill);
    final slots = [
      for (final item in items) ...[
        find.byIcon(item.icon),
        find.text(item.label),
      ],
    ];
    final before = slots.map(tester.getRect).toList();
    final glass = tester.getRect(
      find.byKey(const ValueKey('bottom-bar-glass')),
    );

    void checkGeometry() {
      final rect = tester.getRect(pill);
      expect(rect.width, closeTo(rest.width, 0.01));
      expect(rect.height, closeTo(rest.height, 0.01));
      expect(rect.top, rest.top);
      expect(rect.left, greaterThanOrEqualTo(glass.left));
      expect(rect.right, lessThanOrEqualTo(glass.right));
      for (final (i, slot) in slots.indexed) {
        expect(tester.getRect(slot), before[i]);
      }
    }

    final gesture = await tester.startGesture(rest.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    checkGeometry();
    await gesture.moveTo(tester.getCenter(find.text('记录')));
    await tester.pump(const Duration(milliseconds: 32));
    checkGeometry();
    expect(tester.getRect(pill).left, greaterThan(rest.left));
    await gesture.moveTo(Offset(glass.right + 30, rest.center.dy));
    await tester.pump(const Duration(milliseconds: 32));
    checkGeometry();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(index.value, items.length - 1);
    checkGeometry();

    await tester.tap(find.text('现在'));
    await tester.pump();
    for (var frame = 0; frame < 24; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      checkGeometry();
    }
    await tester.pumpAndSettle();
    expect(tester.getRect(pill), rest);
    expect(index.value, 0);
  });

  testWidgets('按到哪一栏，底座从指尖亮起，松手后褪去', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(buildHarness(index: index));
    ZhixinGlassGlowController glow() => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((paint) => paint.painter)
        .whereType<ZhixinGlassGlowPainter>()
        .single
        .glow;

    expect(glow().visible, isFalse);
    final target = tester.getCenter(find.text('安排'));
    final gesture = await tester.startGesture(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(glow().visible, isTrue, reason: '按别的栏也要有按下的光');
    expect(glow().intensity, greaterThan(0.9));
    final glass = tester.getRect(find.byType(ZhixinLiquidGlass));
    expect(
      glow().origin!.dx + glass.left,
      closeTo(target.dx, 0.5),
      reason: '光从指尖下面亮起',
    );

    await gesture.up();
    await tester.pumpAndSettle();
    expect(glow().visible, isFalse, reason: '松手后褪去');
  });

  testWidgets('减少动态效果时底座退回实色，不画辉光也不放大', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(buildHarness(index: index, reduceMotion: true));
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('现在')),
    );
    await tester.pump();
    final painters = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((paint) => paint.painter);
    expect(painters.whereType<ZhixinGlassGlowPainter>(), isEmpty);
    expect(find.byKey(const ValueKey('bottom-bar-lens')), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('ZhixinBottomBar.clearanceFor 在常规字号保持 79 并在 2.0x 下覆盖增高底栏', (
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

  testWidgets('跨栏切换时中间经过的 Tab 不变主题色，也不触发缩放反应', (tester) async {
    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(buildHarness(index: index));
    final colors = tester.element(find.byType(ZhixinBottomBar)).zhixin.colors;
    final active = colors.primary;
    final inactive = colors.onSurfaceVariant;

    Color? iconColorOf(IconData icon) =>
        tester.widget<Icon>(find.byIcon(icon)).color;
    Color? labelColorOf(String label) =>
        tester.widget<Text>(find.text(label)).style?.color;
    final iconSize = tester.getRect(find.byIcon(FLucideIcons.history)).size;

    void expectRestingSlot(
      IconData icon,
      String label, {
      required String reason,
    }) {
      expect(iconColorOf(icon), inactive, reason: reason);
      expect(labelColorOf(label), inactive, reason: reason);
      expect(tester.getRect(find.byIcon(icon)).size, iconSize, reason: reason);
    }

    // 0 -> 3：中间经过“记录”(1) 与“安排”(2)，全程保持未选中色且不缩放。
    await tester.tap(find.text('我的'));
    await tester.pump();
    for (var elapsed = 0; elapsed < 420; elapsed += 16) {
      await tester.pump(const Duration(milliseconds: 16));
      expectRestingSlot(
        FLucideIcons.history,
        '记录',
        reason: '第 ${elapsed + 16}ms 时中间栏“记录”不能变主题色或有缩放反应',
      );
      expectRestingSlot(
        FLucideIcons.calendarClock,
        '安排',
        reason: '第 ${elapsed + 16}ms 时中间栏“安排”不能变主题色或有缩放反应',
      );
    }
    await tester.pumpAndSettle();
    expect(iconColorOf(FLucideIcons.circleUserRound), active);
    expect(iconColorOf(FLucideIcons.house), inactive);

    // 3 -> 0：反向跨栏同样不点亮中间两栏。
    await tester.tap(find.text('现在'));
    await tester.pump();
    for (var elapsed = 0; elapsed < 420; elapsed += 16) {
      await tester.pump(const Duration(milliseconds: 16));
      expectRestingSlot(
        FLucideIcons.history,
        '记录',
        reason: '反向切换第 ${elapsed + 16}ms 时“记录”应保持静息',
      );
      expectRestingSlot(
        FLucideIcons.calendarClock,
        '安排',
        reason: '反向切换第 ${elapsed + 16}ms 时“安排”应保持静息',
      );
    }
    await tester.pumpAndSettle();
    expect(iconColorOf(FLucideIcons.house), active);

    // 外部直接改 index（如首页按钮跳到“安排”）：中间“记录”同样不变主题色。
    index.value = 2;
    await tester.pump();
    for (var elapsed = 0; elapsed < 420; elapsed += 16) {
      await tester.pump(const Duration(milliseconds: 16));
      expectRestingSlot(
        FLucideIcons.history,
        '记录',
        reason: '程序切栏第 ${elapsed + 16}ms 时中间栏“记录”应保持静息',
      );
    }
    await tester.pumpAndSettle();
    expect(iconColorOf(FLucideIcons.calendarClock), active);

    // 途中改点更远的一栏：从 2 切 0 尚未抵达 0 时改点 3，未抵达的 0 不变主题色，中间经过的 1 保持静息。
    await tester.tap(find.text('现在'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    await tester.tap(find.text('我的'));
    await tester.pump();
    for (var elapsed = 0; elapsed < 420; elapsed += 16) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        iconColorOf(FLucideIcons.house),
        inactive,
        reason: '途中改点“我的”后未抵达的“现在”不能变主题色',
      );
      expect(labelColorOf('现在'), inactive, reason: '途中改点“我的”后未抵达的“现在”文字不能变主题色');
      expectRestingSlot(
        FLucideIcons.history,
        '记录',
        reason: '途中改点“我的”后中间栏“记录”不能闪亮或缩放',
      );
    }
    await tester.pumpAndSettle();
    expect(iconColorOf(FLucideIcons.circleUserRound), active);
  });

  testWidgets('拖动经过中间槽位时实时响应，松手未切换弹回时不点亮中间槽位', (tester) async {
    final index = ValueNotifier<int>(0);
    var acceptChange = true;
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
                  onChange: (next) {
                    if (acceptChange) index.value = next;
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final colors = tester.element(find.byType(ZhixinBottomBar)).zhixin.colors;
    final active = colors.primary;
    final inactive = colors.onSurfaceVariant;

    final nowCenter = tester.getCenter(find.text('现在'));
    final recordsCenter = tester.getCenter(find.text('记录'));
    final planCenter = tester.getCenter(find.text('安排'));

    // 拖动悬停到“记录”上方时，“记录”随胶囊实时变成主题色提示可落位目标。
    final gesture = await tester.startGesture(nowCenter);
    await tester.pump();
    await gesture.moveTo(recordsCenter);
    await tester.pump(const Duration(milliseconds: 32));
    expect(
      tester.widget<Icon>(find.byIcon(FLucideIcons.history)).color,
      active,
    );

    // 拖到“安排”后调用方未接管切换，松手从第 2 栏弹回第 0 栏途中“记录”不再点亮。
    acceptChange = false;
    await gesture.moveTo(planCenter);
    await tester.pump(const Duration(milliseconds: 32));
    await gesture.up();
    await tester.pump();
    for (var elapsed = 0; elapsed < 420; elapsed += 16) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        tester.widget<Icon>(find.byIcon(FLucideIcons.history)).color,
        inactive,
        reason: '未切换弹回原栏时，中间“记录”不能被重新点亮',
      );
    }
    await tester.pumpAndSettle();
    expect(index.value, 0);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/zhixin_bottom_bar.dart';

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
    bool highContrast = false,
    double textScale = 1.0,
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
          size: const Size(390, 844),
          disableAnimations: disableAnimations,
          highContrast: highContrast,
          textScaler: TextScaler.linear(textScale),
        ),
        child: forui.FTheme(
          data: fTheme,
          child: Scaffold(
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

  testWidgets('窄屏与放大文字下悬浮底栏无布局溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final index = ValueNotifier<int>(0);
    addTearDown(index.dispose);

    await tester.pumpWidget(
      buildHarness(index: index, textScale: 1.4, brightness: Brightness.dark),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

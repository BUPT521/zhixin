import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoFullscreenDialogTransition;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';

/// 过渡与按下反馈的边角：列表里的整段淡入、减少动态效果时的收起、按下倍率
/// 与前景色的换挡，以及拿不到导航器时的安卓页面过渡。
Widget _host(Widget child, {bool reduce = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduce),
    child: Scaffold(body: child),
  ),
);

void main() {
  test('柔和弹簧与柔性反馈的默认时长各只有一处取值', () {
    const motion = ZhixinMotion();
    final gentle = motion.springGentleDescription;
    expect(gentle.mass, 1.0);
    expect(gentle.stiffness, 280.0);
    expect(gentle.damping, 33.4665);
    expect(motion.flexDuration, const Duration(milliseconds: 180));
    expect(motion.springSnappyDescription.stiffness, 503.551);
  });

  testWidgets('列表里的新内容整段淡入，换一次触发重新播一遍', (tester) async {
    Widget list(Object? trigger) => _host(
      CustomScrollView(
        slivers: [
          FadeIn.sliver(
            trigger: trigger,
            child: const SliverToBoxAdapter(
              child: SizedBox(height: 80, child: Text('新内容')),
            ),
          ),
        ],
      ),
    );

    await tester.pumpWidget(list(0));
    await tester.pump();
    final fade = find.byType(SliverFadeTransition);
    expect(fade, findsOneWidget);
    expect(
      tester.widget<SliverFadeTransition>(fade).opacity.value,
      lessThan(0.5),
      reason: '首次出现从透明开始',
    );
    await tester.pumpAndSettle();
    expect(tester.widget<SliverFadeTransition>(fade).opacity.value, 1.0);

    // 触发值变化：同一份内容重新淡入一次，不是一直停在全不透明。
    await tester.pumpWidget(list(1));
    await tester.pump();
    expect(
      tester.widget<SliverFadeTransition>(fade).opacity.value,
      lessThan(0.5),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<SliverFadeTransition>(fade).opacity.value, 1.0);
  });

  testWidgets('减少动态效果时可展开的一块收起就直接离场，不留过渡帧', (tester) async {
    Widget reveal(bool visible) => _host(
      ExpandReveal(visible: visible, child: const Text('展开的内容')),
      reduce: true,
    );

    await tester.pumpWidget(reveal(true));
    expect(find.text('展开的内容'), findsOneWidget);

    await tester.pumpWidget(reveal(false));
    await tester.pump();
    expect(find.text('展开的内容'), findsNothing, reason: '没有动画，一帧就移出树');

    await tester.pumpWidget(reveal(true));
    await tester.pump();
    expect(find.text('展开的内容'), findsOneWidget, reason: '展开同样直接出现');
  });

  testWidgets('同一个按下反馈换成更小的收缩倍率之后按新倍率走', (tester) async {
    Widget button({required bool small}) => _host(
      Center(
        child: PressFeedback.scale(small: small, child: const Text('按钮')),
      ),
    );

    double scaleOf() => tester
        .widget<ScaleTransition>(
          find
              .ancestor(
                of: find.text('按钮'),
                matching: find.byType(ScaleTransition),
              )
              .first,
        )
        .scale
        .value;

    await tester.pumpWidget(button(small: false));
    await tester.pumpAndSettle();
    final first = await tester.startGesture(tester.getCenter(find.text('按钮')));
    await tester.pumpAndSettle();
    expect(scaleOf(), closeTo(ZhixinMotion.pressScale, 0.005));
    await first.up();
    await tester.pumpAndSettle();
    expect(scaleOf(), 1.0);

    // 换成小图形那一档：同一个 State 的倍率跟着新参数走。
    await tester.pumpWidget(button(small: true));
    await tester.pumpAndSettle();
    final second = await tester.startGesture(tester.getCenter(find.text('按钮')));
    await tester.pumpAndSettle();
    expect(scaleOf(), closeTo(ZhixinMotion.pressScaleSmall, 0.005));
    await second.up();
    await tester.pumpAndSettle();
    expect(scaleOf(), 1.0);
  });

  testWidgets('整行按下时文字换成前景色，抬起之后退回原来的颜色', (tester) async {
    const foreground = Color(0xFF0B6B3A);
    await tester.pumpWidget(
      _host(
        Center(
          child: PressFeedback.tint(
            color: const Color(0x14000000),
            foreground: foreground,
            child: const Text('整行文字'),
          ),
        ),
      ),
    );

    Color? textColor() => tester
        .widget<AnimatedDefaultTextStyle>(
          find
              .ancestor(
                of: find.text('整行文字'),
                matching: find.byType(AnimatedDefaultTextStyle),
              )
              .first,
        )
        .style
        .color;

    final down = await tester.startGesture(tester.getCenter(find.text('整行文字')));
    await tester.pump();
    expect(textColor(), foreground);

    await down.up();
    await tester.pumpAndSettle();
    expect(textColor(), isNot(foreground));
  });

  testWidgets('全屏对话框推入时走 Cupertino 全屏过渡，播完停在页面上', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme.copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  fullscreenDialog: true,
                  builder: (_) => const Scaffold(body: Text('全屏页')),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(CupertinoFullscreenDialogTransition), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.text('全屏页'), findsOneWidget);
  });

  testWidgets('tint 与 dim 按下反馈不创建 ticker，减少动态效果时跳过隐式动画组件', (tester) async {
    bool hasTicker(WidgetTester tester) => tester
        .state(find.byType(PressFeedback))
        .toDiagnosticsNode()
        .getProperties()
        .any((property) => property.name == 'ticker' && property.value != null);

    await tester.pumpWidget(
      _host(
        const PressFeedback.tint(
          key: ValueKey('tint'),
          color: Color(0x14000000),
          foreground: Color(0xFF0B6B3A),
          child: Text('整行'),
        ),
        reduce: true,
      ),
    );
    expect(hasTicker(tester), isFalse);
    final tint = find.byKey(const ValueKey('tint'));
    expect(
      find.descendant(of: tint, matching: find.byType(AnimatedContainer)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: tint,
        matching: find.byType(AnimatedDefaultTextStyle),
      ),
      findsNothing,
    );

    final pressTint = await tester.startGesture(
      tester.getCenter(find.text('整行')),
    );
    await tester.pump();
    expect(hasTicker(tester), isFalse);
    await pressTint.up();
    await tester.pump();

    await tester.pumpWidget(
      _host(
        const PressFeedback.dim(key: ValueKey('dim'), child: Text('文字')),
        reduce: true,
      ),
    );
    expect(hasTicker(tester), isFalse);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('dim')),
        matching: find.byType(AnimatedOpacity),
      ),
      findsNothing,
    );

    final pressDim = await tester.startGesture(
      tester.getCenter(find.text('文字')),
    );
    await tester.pump();
    expect(hasTicker(tester), isFalse);
    await pressDim.up();
    await tester.pump();
  });
}

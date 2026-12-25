import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';
import 'package:zhixin/ui/design/zhixin_glass_tokens.dart';

/// 可交互玻璃的触摸辉光：手指落下时从指尖亮起，拖动时光跟着走，手势被取消
/// 时也按松手处理；减少动态效果时不扩散、不渐变。
void main() {
  Widget host({bool reduceMotion = false}) => MaterialApp(
    theme: zhixinTheme,
    builder: (context, home) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
      child: forui.FTheme(data: zhixinForuiTheme, child: home!),
    ),
    home: const Scaffold(
      body: Center(
        child: ZhixinGlassGlow(child: SizedBox(width: 120, height: 60)),
      ),
    ),
  );

  ZhixinGlassGlowPainter glowPainterOf(WidgetTester tester) {
    final paint = tester.widget<CustomPaint>(
      find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.painter is ZhixinGlassGlowPainter,
      ),
    );
    return paint.painter! as ZhixinGlassGlowPainter;
  }

  Offset centerOfGlow(WidgetTester tester) =>
      tester.getCenter(find.byType(ZhixinGlassGlow));

  testWidgets('拖动时光跟手指走，手势取消后熄灭', (tester) async {
    await tester.pumpWidget(host());
    await tester.pump();

    var painter = glowPainterOf(tester);
    expect(painter.glow.origin, isNull, reason: '没按过时没有光可画');
    expect(painter.glow.visible, isFalse);

    final gesture = await tester.startGesture(centerOfGlow(tester));
    // 第一帧只是把动画挂上，亮度要到下一帧才开始往上走。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    painter = glowPainterOf(tester);
    expect(painter.glow.origin, const Offset(60, 30), reason: '光从指尖下面亮起');
    expect(painter.glow.visible, isTrue);
    expect(painter.glow.intensity, greaterThan(0));

    await gesture.moveBy(const Offset(20, 12));
    await tester.pump(const Duration(milliseconds: 16));
    painter = glowPainterOf(tester);
    expect(
      painter.glow.origin,
      const Offset(80, 42),
      reason: '拖动时光心跟着手指，不重新从零开始扩散',
    );

    await gesture.cancel();
    await tester.pumpAndSettle();
    painter = glowPainterOf(tester);
    expect(
      painter.glow.intensity,
      closeTo(0, 1e-6),
      reason: '手势被取消与松手一样处理，亮度褪到零',
    );
    expect(painter.glow.visible, isFalse);
    expect(painter.glow.origin, isNull, reason: '熄灭后清空起点');
  });

  testWidgets('辉光绘制在独立重绘边界与忽略指针的底层兄弟节点中', (tester) async {
    await tester.pumpWidget(host());
    final glowPaint = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint && widget.painter is ZhixinGlassGlowPainter,
    );
    expect(
      find.ancestor(of: glowPaint, matching: find.byType(RepaintBoundary)),
      findsWidgets,
    );
    expect(
      find.ancestor(of: glowPaint, matching: find.byType(IgnorePointer)),
      findsWidgets,
    );
  });

  testWidgets('短按抬手后亮度归零即停止扩散动画', (tester) async {
    await tester.pumpWidget(host());
    await tester.pump();

    final gesture = await tester.startGesture(centerOfGlow(tester));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    final painter = glowPainterOf(tester);
    expect(painter.glow.visible, isFalse);
    expect(painter.glow.origin, isNull);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('减少动态效果时按下直接亮到七成，松手当帧熄灭', (tester) async {
    await tester.pumpWidget(host(reduceMotion: true));
    await tester.pump();

    final gesture = await tester.startGesture(centerOfGlow(tester));
    await tester.pump();
    final painter = glowPainterOf(tester);

    expect(painter.glow.spread, closeTo(1, 1e-6), reason: '不扩散，直接铺满整块玻璃');
    expect(
      painter.glow.intensity,
      closeTo(ZhixinGlassTokens.glowReducedIntensity, 1e-6),
    );

    await gesture.up();
    await tester.pump();
    expect(painter.glow.intensity, 0, reason: '不做渐变，松手当帧熄灭');
    expect(painter.glow.origin, isNull);
  });
}

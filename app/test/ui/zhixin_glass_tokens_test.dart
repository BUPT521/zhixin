import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/design/motion.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';
import 'package:zhixin/ui/design/zhixin_glass_tokens.dart';

/// 液态玻璃参数冻结后的最小回归：token 文件是唯一来源，调用处的公开令牌
/// 与动效读取必须落在同一批值上。
void main() {
  test('液态玻璃 token 的时长、曲线与倍数保持冻结值', () {
    expect(ZhixinGlassTokens.travel, const Duration(milliseconds: 96));
    expect(ZhixinGlassTokens.rise, const Duration(milliseconds: 64));
    expect(ZhixinGlassTokens.settle, const Duration(milliseconds: 160));
    expect(ZhixinGlassTokens.glowRise, const Duration(milliseconds: 90));
    expect(ZhixinGlassTokens.glowSpread, const Duration(milliseconds: 420));
    expect(ZhixinGlassTokens.glowFade, const Duration(milliseconds: 380));
    expect(ZhixinGlassTokens.popoverExit, const Duration(milliseconds: 150));

    expect(ZhixinGlassTokens.barMagnification, 1.12);
    expect(ZhixinGlassTokens.segmentMagnification, 1.08);
    expect(ZhixinGlassTokens.pressScale, 1.06);
    expect(ZhixinGlassTokens.tappingLift, 0.8);
    expect(ZhixinGlassTokens.lensChromeStrength, 1.3);
    expect(ZhixinGlassTokens.glowReducedIntensity, 0.7);
    expect(ZhixinGlassTokens.popoverScaleBegin, 0.86);
  });

  test('选中胶囊、透镜、辉光与回落从 token 取值', () {
    expect(ZhixinGlassLens.barGrow, ZhixinGlassTokens.barGrow);
    expect(ZhixinGlassLens.segmentGrow, ZhixinGlassTokens.segmentGrow);
    expect(
      ZhixinGlassLens.barMagnification,
      ZhixinGlassTokens.barMagnification,
    );
    expect(
      ZhixinGlassLens.segmentMagnification,
      ZhixinGlassTokens.segmentMagnification,
    );
    expect(
      ZhixinGlassLens.lensChromeStrength,
      ZhixinGlassTokens.lensChromeStrength,
    );
    expect(
      ZhixinGlassGlowPainter.peakFor(light: true),
      ZhixinGlassTokens.glowPeakLight,
    );
    expect(
      ZhixinGlassGlowPainter.peakFor(light: false),
      ZhixinGlassTokens.glowPeakDark,
    );

    const motion = ZhixinMotion();
    expect(motion.glassRise, ZhixinGlassTokens.rise);
    expect(motion.glassSettle, ZhixinGlassTokens.settle);
    expect(motion.glassSettleCurve, ZhixinGlassTokens.settleCurve);
  });
}

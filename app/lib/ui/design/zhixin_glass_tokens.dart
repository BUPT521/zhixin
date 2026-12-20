import 'package:material_ui/material_ui.dart';

/// 液态玻璃参数的唯一来源：选中胶囊、透镜、触摸辉光与回落四类调参入口。
///
/// 1.0.0 冻结前只在这里调整时长、曲线与倍数，不改结构；数值取自
/// ADR-0134、0140、0144、0148、0149 的现行口径，调用处不再各自写常量。
/// 复审 4.10 与 ADR-0154 决定 6 要求冻结玻璃参数，真机上不好看就改这里。
class ZhixinGlassTokens {
  const ZhixinGlassTokens._();

  // ---- 选中胶囊与透镜 ----

  /// 底栏透镜相对槽位的放大量：宽高各多三成。
  static const ({double x, double y}) barGrow = (x: 0.30, y: 0.30);

  /// 分段控件透镜的放大量：宽高各多两成半。
  static const ({double x, double y}) segmentGrow = (x: 0.25, y: 0.25);

  /// 拖动速度带来的横向拉伸上限，与纵向补偿比例。
  static const double stretchX = 0.06;
  static const double stretchYRatio = 0.45;

  /// 透镜完全浮起时选中项的放大倍数。
  static const double barMagnification = 1.12;
  static const double segmentMagnification = 1.08;

  /// 透镜内部光的强度，与切面强度的倍数。
  static const double lensGlow = 0.08;
  static const double lensChromeStrength = 1.3;

  /// 透镜色纱的白色透明度：浅色与深色。
  static const double lensTintLight = 0.10;
  static const double lensTintDark = 0.05;

  /// 透镜内部光的半径倍数（相对最长边）与次环透明度。
  static const double lensGlowRadius = 0.6;
  static const double lensGlowSecondary = 0.4;

  /// 透镜切面强度的分档数：按浮起进度取整，复用同一个画笔。
  static const int lensChromeSteps = 100;

  // ---- 行进、浮起与回落 ----

  /// 点按切换时胶囊移向目标中心的时长与曲线。
  static const Duration travel = Duration(milliseconds: 96);
  static const Curve travelCurve = Curves.easeOutCubic;

  /// 点按时的浮起高度倍数，与等位移基本完成再放大所用的曲线。
  static const double tappingLift = 0.8;
  static const Curve tappingLiftCurve = Interval(0.5, 1, curve: Curves.easeOut);

  /// 按住、拖动时快速浮起的时长与曲线。
  static const Duration rise = Duration(milliseconds: 64);
  static const Curve liftCurve = Curves.easeOut;

  /// 松手后回到静息尺寸的回落时长与曲线（ADR-0148、ADR-0149）。
  static const Duration settle = Duration(milliseconds: 160);
  static const Curve settleCurve = Curves.easeInOut;

  /// 玻璃按钮按下时的收缩倍数。
  static const double pressScale = 1.06;

  // ---- 触摸辉光 ----

  /// 亮起、扩散与褪去的时长。
  static const Duration glowRise = Duration(milliseconds: 90);
  static const Duration glowSpread = Duration(milliseconds: 420);
  static const Duration glowFade = Duration(milliseconds: 380);

  /// 亮度与扩散的曲线。
  static const Curve glowIntensityCurve = Curves.easeOut;
  static const Curve glowSpreadCurve = Curves.easeOutCubic;

  /// 减少动态效果时的亮度倍数。
  static const double glowReducedIntensity = 0.7;

  /// 光心的峰值强度：浅色与深色。
  static const double glowPeakLight = 0.22;
  static const double glowPeakDark = 0.18;

  /// 光斑半径的起点与终点倍数：终点取短边与长边中较大的一个。
  static const double glowRadiusStart = 0.6;
  static const double glowRadiusEndShort = 1.1;
  static const double glowRadiusEndLong = 0.55;

  /// 光斑从光心到外圈的衰减比例。
  static const double glowSecondary = 0.45;

  // ---- 弹出菜单与下拉的收起（回落） ----

  /// 收起时长与缩放起点倍数。
  static const Duration popoverExit = Duration(milliseconds: 150);
  static const double popoverScaleBegin = 0.86;

  /// 展开与收起的淡入淡出曲线，以及收起曲线。
  static const Curve popoverFadeInCurve = Interval(
    0,
    0.4,
    curve: Curves.easeOut,
  );
  static const Curve popoverFadeOutCurve = Curves.easeIn;
  static const Curve popoverCollapseCurve = Curves.easeInCubic;
}

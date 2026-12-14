import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui'
    show
        ColorFilter,
        FragmentProgram,
        FragmentShader,
        ImageFilter,
        PathFillType,
        PictureRecorder;

import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';

/// 悬浮控制层的 Apple Liquid Glass 材质令牌与基础原语。
///
/// 玻璃材质仅用于悬浮在内容之上的控制层（底栏胶囊、顶栏悬浮按钮组、短提示、弹出
/// 菜单、下拉选择、半屏面板与讨论页输入胶囊），内容卡片与正文区保持纯白/纯黑高
/// 对比度。系统开启“减少动态效果”“高对比度”或“减少透明度”时自动退回不透明实色
/// 表面。
///
/// 这里的数一律取自参考实现
/// [liquid_glass_renderer](https://github.com/whynotmake-it/flutter_liquid_glass)
/// 的 iOS 27 常规玻璃（MIT，Tim Lehmann）：面层传递、高光 0.6、轮廓 0.43、内阴影
/// 0.036／深 16／偏 6／方向性 0.5，毛玻璃按短边从 2.1 到 8。三种面共用这一套数：
/// 控制层是“毛玻璃 + 面层换算 + 切面 + 内阴影”，面板层（菜单、下拉、半屏面板、长按
/// 卡片）是“毛玻璃 + 底色纱 + 切面”，遮罩层只把模糊放大到 12。按参数用 Flutter 自带
/// 的渐变、描边与颜色矩阵复现，不引入该包：对方的完整效果依赖 Impeller 与 Flutter
/// GPU 预览接口，我们不接受这个运行条件。取舍见 ADR-0107。
class ZhixinGlass {
  const ZhixinGlass._();

  // ---- 参考实现的拟合参数；改动时对照 liquid_glass_settings.dart 的默认值 ----

  /// 高光强度（`LiquidGlassSettings.highlight`）。
  static const double highlight = 0.6;

  /// 高光线的宽度（`GlassRim.highlightWidth`）。
  static const double glintWidth = 1.2;

  /// 柔光与高光的权重比（`kGlintBleed`），覆盖四倍宽度。
  static const double glintBleed = 0.21;

  /// 柔光覆盖的宽度倍数（`kGlintBleedReach`）。
  static const double glintBleedReach = 4.0;

  /// 高光峰值的换算系数（`kGlintPeak`）与加色光的缩放（`kAdditiveHighlightScale`）。
  static const double glintPeak = 0.252;
  static const double glintScale = 0.75;

  /// 高光的目标亮度，高于 SDR 白；落到 SDR 上按加色光叠加。
  static const double glintTarget = 1.6;

  /// 暗色轮廓的宽度、强度与方向性（`GlassRim.contourWidth` 与常规玻璃的设置）。
  static const double contourWidth = 0.75;
  static const double contourStrength = 0.43;
  static const double contourDirectionality = 0.77;

  /// 顶壁内阴影的强度、深度、偏移与方向性（`GlassRim.bevelShadow*`）。
  static const double bevelStrength = 0.036;

  /// 短边小于这个值的胶囊不画内阴影：深度 16 在 56 以下会盖住近半块面，
  /// 也只省下一遍铺满玻璃的绘制。
  static const double bevelMinShortSide = 56;
  static const double bevelDepth = 16;
  static const double bevelOffset = 6;
  static const double bevelDirectionality = 0.5;

  /// 大面板上内阴影的增能上限（参考实现按短边最多放大到 1.875 倍）。
  static const double bevelEnergyMax = 1.875;

  /// 高光按加色光叠上去的权重：参考实现把 1.6 的亮度按 0.151 加到面上。
  static double get glintAmount =>
      highlight * glintPeak * glintScale * glintTarget;

  /// 交给着色器的高光强度：着色器里自己会乘峰值系数、加色缩放与目标亮度。
  ///
  /// 深色多给一档：纯黑页面上没有背景可透，边缘光要更亮，玻璃才不是一块纯色板。
  static double glintShaderWeight({required bool light}) =>
      highlight * glintTarget * (light ? 1.0 : 2.2);

  /// 模态卡片背后的模糊雾度：长按快捷菜单的整屏遮罩与对话框卡片共用这一档。
  ///
  /// 卡片上压着 0.72 到 0.86 的卡片色纱，模糊只用于把背后的正文推开一层，不必
  /// 糊成一块色板；参考实现把遮罩放大到 16，实机看上去偏重，这里收到 12。改小了
  /// 也不会省下采样成本，滤镜本身仍是一个静态实例，不随进出场动画逐帧新建。
  static const double modalBackdropSigma = 12;

  /// 模态卡片背后的模糊滤镜；遮罩与对话框卡片共用同一个实例。
  static final ImageFilter modalBackdropFilter = ImageFilter.blur(
    sigmaX: modalBackdropSigma,
    sigmaY: modalBackdropSigma,
    tileMode: TileMode.clamp,
  );

  /// 浮层展开与收起时的背景模糊，停稳后回到 [blurFor]。
  ///
  /// 弹层一张开就换成完整雾度会闪一下，四档缓存让模糊跟着缩放走，同时避免过渡期间
  /// 逐帧新建高斯核。
  static ImageFilter _popoverBackgroundFilter(
    BuildContext context,
    double animation,
  ) => blurRamp(progress: animation);

  static ImageFilter Function(BuildContext, double)?
  _providePopoverBackgroundFilter() => _popoverBackgroundFilter;

  static ImageFilter Function(BuildContext, double)?
  _noPopoverBackgroundFilter() => null;

  /// 在祖先存在 [BackdropGroup] 时共享背景采样，否则使用独立 [BackdropFilter]。
  ///
  /// 不给 [filter] 时按当前主题与短边取面层滤镜，浅色与深色各自换算，不再共用一套。
  static Widget backdropFilter(
    BuildContext context, {
    ImageFilter? filter,
    required Widget child,
    double shortSide = 94,
  }) {
    final resolved =
        filter ?? filterFor(light: context.isLight, shortSide: shortSide);
    if (BackdropGroup.of(context) != null) {
      return BackdropFilter.grouped(filter: resolved, child: child);
    }
    return BackdropFilter(filter: resolved, child: child);
  }

  /// 毛玻璃强度：参考实现按玻璃短边取，63 处 2.1、94 处 4.5、118 处 5.6、150 处 8。
  static double frostFor(double shortSide) {
    double smooth(double t) {
      final clamped = t.clamp(0.0, 1.0);
      return clamped * clamped * (3 - 2 * clamped);
    }

    final s = shortSide.isFinite && shortSide > 0 ? shortSide : 94.0;
    return 2.1 +
        2.4 * smooth((s - 63) / 31) +
        1.1 * smooth((s - 94) / 24) +
        2.4 * ((s - 118) / 32).clamp(0.0, 1.0);
  }

  /// 玻璃面层的传递参数：面 = 自发光 + 透射率 × 亮度 + 色度增益 × (背景 − 亮度)。
  ///
  /// 三项在参考实现的 iOS 27 拟合（浅色 #FDFCFD 0.4032／0.5994／1.169，深色 #202020
  /// 1.0／0.52625／1.005）上统一往透明的方向挪了一档：浅色自发光按 0.30 叠上去、透射
  /// 0.70、色度 1.20，深色自发光按 0.80 叠上去、透射 0.60、色度 1.04。浅色各项之和仍是
  /// 1，纯白内容上到纯白，浅色画布上落在 #F3F3F4 附近，只比画布亮 3 阶；压在深色内容上
  /// 时自发光从四成降到三成。深色纯黑底上的玻璃从 #202020 落到 #1A1A1A，亮处透上来的
  /// 比例从 0.53 提到 0.60。参考实现还给亮度加了一条中间调抬升（浅 0.216、深 0.583），
  /// 那是亮度的二次项，颜色矩阵做不到，这里按两端准确、中间调偏暗处理，差最多 8 阶。
  static ({
    Color emission,
    double alpha,
    double transmittance,
    double chromaGain,
  })
  faceTransfer({required bool light}) => light
      ? (
          emission: const Color(0xFFFDFCFD),
          alpha: 0.30,
          transmittance: 0.70,
          chromaGain: 1.20,
        )
      : (
          emission: const Color(0xFF202020),
          alpha: 0.80,
          transmittance: 0.60,
          chromaGain: 1.04,
        );

  /// 将背景亮度换算到玻璃面的亮度权重。
  static const double _redLuma = 0.2126;
  static const double _greenLuma = 0.7152;
  static const double _blueLuma = 0.0722;

  static ColorFilter _faceColorFilter({required bool light}) {
    final face = faceTransfer(light: light);
    final chroma = face.chromaGain;
    final k = face.transmittance - chroma;
    final red = k * _redLuma;
    final green = k * _greenLuma;
    final blue = k * _blueLuma;
    final emissionRed = face.emission.r * face.alpha * 255.0;
    final emissionGreen = face.emission.g * face.alpha * 255.0;
    final emissionBlue = face.emission.b * face.alpha * 255.0;
    return ColorFilter.matrix(<double>[
      chroma + red,
      green,
      blue,
      0,
      emissionRed,
      red,
      chroma + green,
      blue,
      0,
      emissionGreen,
      red,
      green,
      chroma + blue,
      0,
      emissionBlue,
      0,
      0,
      0,
      1,
      0,
    ]);
  }

  static final ColorFilter _lightFaceMatrix = _faceColorFilter(light: true);
  static final ColorFilter _darkFaceMatrix = _faceColorFilter(light: false);

  static final Map<(bool, int), ImageFilter> _faceFilters = {};
  static final Map<int, ImageFilter> _blurFilters = {};

  /// 对话框遮罩用的滤镜：整屏模糊与长按快捷菜单同一档，再按动画进度叠遮罩色。
  ///
  /// 模糊只按进度在四档现成滤镜之间切换（[modalBarrierBlur]），不采用 forui 默认
  /// 那种按进度新建高斯核的做法：关闭时遮罩、底栏与页面收尾挤在同一段 150 毫秒里，
  /// 逐帧新算一个整屏核会掉帧。染色仍随动画连续变化，模糊只有四次量化，150 毫秒
  /// 内看不出台阶。系统开启“减少透明度”时只染色，不做模糊。
  static ImageFilter dialogBarrierFilter(
    BuildContext context,
    double animation,
  ) {
    final barrier = forui.FTheme.of(context).colors.barrier;
    final color = Color.lerp(Colors.transparent, barrier, animation) ?? barrier;
    final tint = ColorFilter.mode(color, BlendMode.srcOver);
    if (context.reduceTransparency) return tint;
    return ImageFilter.compose(outer: modalBarrierBlur(animation), inner: tint);
  }

  /// 遮罩模糊的四档：从 0 按 [modalBackdropSigma] 的四分之一升到整档，停在
  /// [modalBackdropFilter]。
  ///
  /// 与 [blurRamp] 同一做法，进出场那 150 毫秒里只在这四个滤镜之间切换，不新建
  /// 高斯核；档位按 sigma 的两倍值进缓存，与面板层的档落在同一张表里。颜色矩阵与
  /// 模糊可交换，所以四档只负责模糊，染色由调用方逐帧叠上去。动画从 0 起算，第一
  /// 档就是 0，遮罩不会在刚出现的那一帧先糊一下再淡入。
  static ImageFilter modalBarrierBlur(double animation) {
    final p = animation.clamp(0.0, 1.0);
    if (p >= 0.999) return modalBackdropFilter;
    final bucket = (p * 4).round().clamp(0, 3);
    final key = (modalBackdropSigma * bucket / 2).round();
    return _blurFilters[key] ??= ImageFilter.blur(
      sigmaX: key / 2,
      sigmaY: key / 2,
      tileMode: TileMode.clamp,
    );
  }

  /// 控制层的面层滤镜：先按短边毛玻璃，再按 [faceTransfer] 换算颜色。
  ///
  /// 每个 (外观, 毛玻璃档位) 只建一次，滚动与重绘期间不再新建。
  static ImageFilter filterFor({required bool light, double shortSide = 94}) {
    final bucket = (frostFor(shortSide) * 2).round();
    // 模糊放在最外层：Impeller 只在最外层是模糊时才把这一次采样收进浮层矩形。
    // 颜色矩阵是逐像素的线性变换，与模糊可交换，所以两层的先后不改变结果。
    return _faceFilters[(light, bucket)] ??= ImageFilter.compose(
      outer: ImageFilter.blur(
        sigmaX: bucket / 2,
        sigmaY: bucket / 2,
        tileMode: TileMode.clamp,
      ),
      inner: light ? _lightFaceMatrix : _darkFaceMatrix,
    );
  }

  /// 面板层与遮罩层的滤镜：只模糊。
  ///
  /// 面板底面上已经压了一层 0.72 到 0.86 的卡片色纱，面层换算只能透出剩下的一到三成，
  /// 再付一次全块颜色矩阵没有收益；遮罩底同理，它下面本来就是全屏内容。
  static ImageFilter blurFor({double shortSide = 94}) {
    final bucket = (frostFor(shortSide) * 2).round();
    return _blurFilters[bucket] ??= ImageFilter.blur(
      sigmaX: bucket / 2,
      sigmaY: bucket / 2,
      tileMode: TileMode.clamp,
    );
  }

  /// 浮层展开时的四档模糊，停稳后回到 [blurFor]。
  ///
  /// 档位按 (进度, 短边) 落在同一个缓存里，两个短边不同的浮层不会互相顶掉。
  static ImageFilter blurRamp({
    required double progress,
    double shortSide = 94,
  }) {
    final p = progress.clamp(0.0, 1.0);
    if (p >= 0.999) return blurFor(shortSide: shortSide);
    final bucket = (p * 4).round().clamp(0, 3);
    final sigma = frostFor(shortSide) * (bucket + 1) / 4;
    final key = (sigma * 2).round();
    return _blurFilters[key] ??= ImageFilter.blur(
      sigmaX: key / 2,
      sigmaY: key / 2,
      tileMode: TileMode.clamp,
    );
  }

  /// 背景已知且平坦时的面层颜色，省掉一次背景采样：分段控件的选中滑块盖住的
  /// 只有轨道底色，面层颜色可以直接算出来。
  static Color faceOn(Color backdrop, {required bool light}) {
    final face = faceTransfer(light: light);
    final y =
        _redLuma * backdrop.r +
        _greenLuma * backdrop.g +
        _blueLuma * backdrop.b;
    double channel(double value, double emission) =>
        (emission * face.alpha +
                face.transmittance * y +
                face.chromaGain * (value - y))
            .clamp(0.0, 1.0);
    return Color.from(
      alpha: 1,
      red: channel(backdrop.r, face.emission.r),
      green: channel(backdrop.g, face.emission.g),
      blue: channel(backdrop.b, face.emission.b),
    );
  }

  /// 置于深色模态遮罩之上的磨砂渐变底面（用于底部弹窗与快捷菜单卡片），保证文本对比度。
  ///
  /// 上缘到下缘的不透明度浅色 0.86／0.78、深色 0.80／0.72：背后滚动的正文透上来两成
  /// 上下，面板在模糊背景上仍是一层读得清文字的色纱，边框交给描边与切面。
  static LinearGradient frostedGradient({
    required Color cardColor,
    required bool light,
  }) => LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: light
        ? [cardColor.withValues(alpha: 0.86), cardColor.withValues(alpha: 0.78)]
        : [
            cardColor.withValues(alpha: 0.80),
            cardColor.withValues(alpha: 0.72),
          ],
  );

  /// 模态卡片共用的磨砂底面：长按快捷菜单与对话框都取这一份。
  ///
  /// 两处的卡片都压在模态遮罩上，底色不是给正文垫的白纸，而是一层卡片色纱，让
  /// 标题、行与按钮在模糊背景上保持对比度；底色、描边、阴影与磨砂程度从这里取，
  /// 免得各写一遍之后一份是实色、一份是渐变。圆角默认取强调圆角
  /// [ZhixinRadius.feature]，两处只有这一档，长按卡片不再比对话框小一档。
  static ZhixinGlassDecoration frostedCard(
    BuildContext context, {
    BorderRadius? borderRadius,
  }) {
    final theme = context.zhixin;
    return ZhixinGlassDecoration(
      cardColor: theme.colors.card,
      solidBorderColor: theme.colors.outlineVariant,
      light: context.isLight,
      reduceTransparency: context.reduceTransparency,
      borderRadius: borderRadius ?? theme.radius.feature,
      subtleShadow: true,
      frosted: true,
    );
  }

  /// 为 [forui.FDialog] 生成与长按快捷菜单一致的磨砂卡片样式。
  ///
  /// 对话框的遮罩已经整屏模糊（见 [dialogBarrierFilter]），卡片只叠一层卡片色纱，
  /// 不再自己补一次背景模糊；减少透明度时 [frostedCard] 退回实色卡片。
  static forui.FDialogStyleDelta dialogStyle(BuildContext context) {
    return forui.FDialogStyleDelta.delta(
      decoration: forui.DecorationDelta.value(frostedCard(context)),
    );
  }

  /// 为 [ZhixinSheet] 生成兼顾遮罩底色对比度的磨砂底面装饰，仅在顶缘保留 0.5px 分隔线。
  static BoxDecoration sheetDecoration({
    required Color cardColor,
    required Color borderColor,
    required bool light,
    required bool reduceTransparency,
  }) {
    final topBorder = Border(
      top: BorderSide(
        color: borderColor.withValues(
          alpha: reduceTransparency ? 1.0 : (light ? 0.8 : 0.9),
        ),
        width: 0.5,
      ),
    );
    if (reduceTransparency) {
      return BoxDecoration(color: cardColor, border: topBorder);
    }
    return BoxDecoration(
      gradient: frostedGradient(cardColor: cardColor, light: light),
      border: topBorder,
    );
  }

  static final List<BoxShadow> _lightSubtleShadows = List.unmodifiable([
    BoxShadow(
      color: const Color(0xFF000000).withValues(alpha: 0.06),
      blurRadius: 10,
      offset: const Offset(0, 3),
    ),
    BoxShadow(
      color: const Color(0xFF000000).withValues(alpha: 0.06),
      blurRadius: 22,
      offset: const Offset(0, 8),
    ),
  ]);

  static final List<BoxShadow> _lightSubtleReducedShadows = List.unmodifiable([
    BoxShadow(
      color: const Color(0xFF000000).withValues(alpha: 0.07),
      blurRadius: 10,
      offset: const Offset(0, 3),
    ),
    BoxShadow(
      color: const Color(0xFF000000).withValues(alpha: 0.05),
      blurRadius: 22,
      offset: const Offset(0, 8),
    ),
  ]);

  static final List<BoxShadow> _lightShadows = List.unmodifiable([
    BoxShadow(
      color: const Color(0xFF000000).withValues(alpha: 0.07),
      blurRadius: 12,
      offset: const Offset(0, 4),
    ),
    BoxShadow(
      color: const Color(0xFF000000).withValues(alpha: 0.08),
      blurRadius: 28,
      offset: const Offset(0, 10),
    ),
  ]);

  static final List<BoxShadow> _lightReducedShadows = List.unmodifiable([
    BoxShadow(
      color: const Color(0xFF000000).withValues(alpha: 0.08),
      blurRadius: 12,
      offset: const Offset(0, 4),
    ),
    BoxShadow(
      color: const Color(0xFF000000).withValues(alpha: 0.06),
      blurRadius: 28,
      offset: const Offset(0, 10),
    ),
  ]);

  static final List<BoxShadow> _darkSubtleShadows = List.unmodifiable([
    BoxShadow(
      color: const Color(0xFF000000).withValues(alpha: 0.36),
      blurRadius: 18,
      offset: const Offset(0, 8),
    ),
  ]);

  static final List<BoxShadow> _darkShadows = List.unmodifiable([
    BoxShadow(
      color: const Color(0xFF000000).withValues(alpha: 0.44),
      blurRadius: 24,
      offset: const Offset(0, 10),
    ),
  ]);

  /// 纯净外投影参数；配合 [ZhixinGlassShadowPainter] 挖空内部绘制，不染脏玻璃底色。
  static List<BoxShadow> outerShadows({
    required bool light,
    required bool reduceTransparency,
    bool subtle = false,
  }) {
    if (light) {
      if (subtle) {
        return reduceTransparency
            ? _lightSubtleReducedShadows
            : _lightSubtleShadows;
      }
      return reduceTransparency ? _lightReducedShadows : _lightShadows;
    }
    return subtle ? _darkSubtleShadows : _darkShadows;
  }

  static bool _warmedUp = false;

  /// 在首帧后空闲时机预热常见液态玻璃胶囊几何缓存与光栅管线，降低首次进入二级页的着色编译顿挫。
  static Future<void> warmup() async {
    if (_warmedUp) return;
    _warmedUp = true;
    const pillSize = Size(44, 44);
    const pillRadius = kPillRadius;
    const unitRect = Rect.fromLTWH(0, 0, 16, 16);
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    for (final light in const [true, false]) {
      ZhixinGlassShadowPainter(
        borderRadius: pillRadius,
        textDirection: TextDirection.ltr,
        light: light,
        reduceTransparency: false,
        subtle: true,
      ).paint(canvas, pillSize);
      ZhixinGlassChromePainter(
        borderRadius: pillRadius,
        textDirection: TextDirection.ltr,
        light: light,
        reduceTransparency: false,
        solidBorderColor: const Color(0xFFE5E5EA),
      ).paint(canvas, pillSize);
      // 面层滤镜走一次完整的离屏合成：模糊核、颜色矩阵与超椭圆裁剪在第一次绘制前就绪。
      canvas.saveLayer(
        unitRect,
        Paint()..imageFilter = filterFor(light: light),
      );
      canvas.clipRSuperellipse(
        RSuperellipse.fromRectAndRadius(unitRect, const Radius.circular(8)),
      );
      canvas.drawRect(unitRect, Paint()..color = const Color(0xFFFFFFFF));
      canvas.restore();
    }
    // 同步预热模态遮罩模糊、磨砂底面与超椭圆裁剪，减少首滚/首弹管线编译。
    final unitRse = RSuperellipse.fromRectAndRadius(
      unitRect,
      const Radius.circular(6),
    );
    canvas.save();
    canvas.clipRSuperellipse(unitRse);
    canvas.drawRect(
      unitRect,
      Paint()
        ..shader = frostedGradient(
          cardColor: const Color(0xFFFFFFFF),
          light: true,
        ).createShader(unitRect),
    );
    canvas.restore();
    canvas.saveLayer(unitRect, Paint()..imageFilter = modalBackdropFilter);
    canvas.drawRect(unitRect, Paint()..color = const Color(0x47000000));
    canvas.restore();
    // 切面着色器：三档各画一次，让管线在首帧前编译完。
    if (ZhixinGlassSurface.available) {
      for (var pass = 0; pass < 3; pass++) {
        final shader = ZhixinGlassSurface.shader(
          size: unitRect.size,
          radius: 8,
          pixelRatio: 3,
          pass: pass,
          glint: ZhixinGlass.glintAmount,
          contour: ZhixinGlass.contourStrength,
          bevel: ZhixinGlass.bevelStrength,
        );
        if (shader == null) continue;
        canvas.drawRect(
          unitRect,
          Paint()
            ..shader = shader
            ..blendMode = pass == 1 ? BlendMode.plus : BlendMode.srcOver,
        );
      }
    }
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(16, 16);
      image.dispose();
    } catch (_) {
      // 无图形上下文环境（如纯逻辑测试）跳过栅格预热。
    } finally {
      picture.dispose();
    }
  }

  static ({
    ZhixinTheme theme,
    forui.FThemeData fTheme,
    bool light,
    bool reduceTransparency,
    double hairline,
    BorderRadius radius,
    ZhixinGlassDecoration decoration,
    Color dividerColor,
    forui.FVariantsDelta<
      forui.FTappableVariantConstraint,
      forui.FTappableVariant,
      Decoration,
      forui.DecorationDelta
    >
    itemContentDecoration,
  })
  _menuTokens(BuildContext context) {
    final theme = context.zhixin;
    final fTheme = forui.FTheme.of(context);
    final light = context.isLight;
    final reduceTransparency = context.reduceTransparency;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final hairline = dpr > 0 ? 1.0 / dpr : 0.5;
    // 浮层外框取强调卡片那一档圆角；菜单项的按下与选中直接铺满整行，四角不在
    // 这一层画，交给外层浮层的圆角裁切，首末行因此与外框是同一条曲线，中间几行
    // 就是一条整宽的色带，不再出现“外圈很圆、里圈一块小圆角”的错位。
    final radius = theme.radius.feature;

    final dividerColor = theme.colors.outlineVariant.withValues(
      alpha: reduceTransparency ? 1.0 : (light ? 0.55 : 0.45),
    );
    final pressedBg = reduceTransparency
        ? theme.colors.surfaceContainerHigh
        : (light
              ? const Color(0xFF000000).withValues(alpha: 0.06)
              : const Color(0xFFFFFFFF).withValues(alpha: 0.10));
    final focusedBg = theme.colors.primary.withValues(
      alpha: light ? 0.10 : 0.18,
    );

    final decoration = ZhixinGlassDecoration(
      cardColor: theme.colors.card,
      solidBorderColor: theme.colors.outlineVariant,
      light: light,
      reduceTransparency: reduceTransparency,
      borderRadius: radius,
      subtleShadow: true,
    );

    // 每个状态都写明同一种形状：变体上的装饰以 Forui 自己的原值为底，那一份
    // 带零圆角，只改颜色会得到一条方角底色；这里统一成直角，由外层裁出圆角。
    const itemShape = RoundedSuperellipseBorder();
    final itemContentDecoration =
        forui.FVariantsDelta<
          forui.FTappableVariantConstraint,
          forui.FTappableVariant,
          Decoration,
          forui.DecorationDelta
        >.delta([
          .base(
            forui.DecorationDelta.value(
              ShapeDecoration(shape: itemShape, color: Colors.transparent),
            ),
          ),
          .exact({
            .hovered,
            .pressed,
          }, .shapeDelta(color: pressedBg, shape: itemShape)),
          .exact({.focused}, .shapeDelta(color: focusedBg, shape: itemShape)),
          .exact(
            {.disabled},
            forui.DecorationDelta.value(
              ShapeDecoration(shape: itemShape, color: Colors.transparent),
            ),
          ),
        ]);

    return (
      theme: theme,
      fTheme: fTheme,
      light: light,
      reduceTransparency: reduceTransparency,
      hairline: hairline,
      radius: radius,
      decoration: decoration,
      dividerColor: dividerColor,
      itemContentDecoration: itemContentDecoration,
    );
  }

  /// 为 [forui.FPopoverMenu] 生成液态玻璃浮层样式，高对比度/减少透明度时退回实色卡片。
  static forui.FPopoverMenuStyle popoverMenuStyle(
    BuildContext context, {
    double? maxWidth,
  }) {
    final tokens = _menuTokens(context);
    final base = tokens.fTheme.popoverMenuStyle;

    return base.copyWith(
      maxWidth: maxWidth ?? base.maxWidth,
      decoration: forui.DecorationDelta.value(tokens.decoration),
      backgroundFilter: tokens.reduceTransparency
          ? _noPopoverBackgroundFilter
          : _providePopoverBackgroundFilter,
      tileGroupStyle: forui.FTileGroupStyleDelta.delta(
        decoration: forui.DecorationDelta.value(
          ShapeDecoration(
            shape: RoundedSuperellipseBorder(borderRadius: tokens.radius),
          ),
        ),
        dividerColor: forui.FVariants.all(tokens.dividerColor),
        dividerWidth: tokens.hairline,
        tileStyles: .delta([
          .all(
            .delta(
              backgroundColor: forui.FVariants.all(Colors.transparent),
              contentDecoration: tokens.itemContentDecoration,
            ),
          ),
        ]),
      ),
    );
  }

  /// 为 [forui.FSelect] 生成下拉液态玻璃浮层样式，高对比度/减少透明度时退回实色卡片。
  static forui.FSelectStyle selectStyle(BuildContext context) {
    final tokens = _menuTokens(context);
    return tokens.fTheme.selectStyle.copyWith(
      contentStyle: .delta(
        // 选项与菜单项一样铺满整行，内边距清零；圆角由浮层自己裁。
        padding: const forui.EdgeInsetsGeometryDelta.value(EdgeInsets.zero),
        decoration: forui.DecorationDelta.value(tokens.decoration),
        backgroundFilter: tokens.reduceTransparency
            ? _noPopoverBackgroundFilter
            : _providePopoverBackgroundFilter,
        sectionStyle: .delta(
          dividerColor: forui.FVariants.all(tokens.dividerColor),
          dividerWidth: tokens.hairline,
          itemStyle: .delta(
            // 选项自己那圈横向 4 的内边距清零：Forui 把按下与选中的底色画在这圈
            // 内边距里面，留着它就在浮层左右各留出一道缝。清零之后中间几行是一条
            // 铺到边框的色带，首末两行由外层的圆角裁切。
            padding: const forui.EdgeInsetsGeometryDelta.value(EdgeInsets.zero),
            backgroundColor: forui.FVariants.all(Colors.transparent),
            contentDecoration: tokens.itemContentDecoration,
          ),
        ),
      ),
    );
  }
}

/// 切面着色器：程序只编译一次，每次绘制按尺寸与参数新建一个 shader 实例。
///
/// 画的是内阴影、加色高光与暗色轮廓三档：内阴影画在面层换算之前，只压透射光；
/// 高光与轮廓画在面层之上。程序没就绪（加载失败或首次绘制早于加载）时，
/// [ZhixinGlassChromePainter] 与 [ZhixinGlassBevelPainter] 退回渐变近似。
class ZhixinGlassSurface {
  ZhixinGlassSurface._();

  static const String asset = 'shaders/zhixin_glass_surface.frag';

  static FragmentProgram? _program;
  static bool _loading = false;

  /// 着色器是否可用。
  static bool get available => _program != null;

  /// 加载并编译切面着色器；失败时保持不可用，切面走渐变近似。
  static Future<void> load() async {
    if (_program != null || _loading) return;
    _loading = true;
    try {
      _program = await FragmentProgram.fromAsset(asset);
    } catch (_) {
      _program = null;
    } finally {
      _loading = false;
    }
  }

  /// 超椭圆的几何参数：照 Flutter 的 `round_superellipse_param.cc` 推出来的
  /// 两轴次数与弧张角、圆心、半轴与弧半径，共十二个数，供着色器求有符号距离。
  ///
  /// 与 Flutter 画裁剪路径用的是同一套构造，着色器的轮廓因此与裁剪边重合，不再是
  /// 圆角矩形的近似。
  static List<double> rseParameters(Size size, double cornerRadius) {
    final halfWidth = size.width / 2;
    final halfHeight = size.height / 2;
    final radius = cornerRadius
        .clamp(0.0, math.min(halfWidth, halfHeight))
        .toDouble();
    final top = _rseOctant(halfWidth, radius);
    final right = _rseOctant(halfHeight, radius);
    return <double>[
      top.$1,
      right.$1,
      top.$2,
      right.$2,
      top.$3.dx,
      top.$3.dy,
      right.$3.dx,
      right.$3.dy,
      halfWidth,
      halfHeight,
      top.$4,
      right.$4,
    ];
  }

  static (double, double) _rseNAndXj(double ratio) {
    const table = <(double, double)>[
      (2.00000000, 1.13276676),
      (2.18349805, 1.20311921),
      (2.33888662, 1.28698796),
      (2.48660575, 1.36351941),
      (2.62226596, 1.44717976),
      (2.75148990, 1.53385819),
      (3.36298265, 1.98288283),
      (4.08649929, 2.23811846),
      (4.85481134, 2.47563463),
      (5.62945551, 2.72948597),
      (6.43023796, 2.98020421),
    ];
    if (ratio > 5.0) {
      final n = 1.559599389 * (ratio - 5.0) + table.last.$1;
      final kXj = 0.522807185 * (ratio - 5.0) + table.last.$2;
      return (n, 1.0 - 1.0 / kXj);
    }
    final clampedRatio = ratio.clamp(2.0, 5.0);
    final steps = clampedRatio < 2.5
        ? (clampedRatio - 2.0) * 10.0
        : (clampedRatio - 2.5) * 2.0 + 5.0;
    final left = steps.floor().clamp(0, table.length - 2);
    final fraction = steps - left;
    final a = table[left];
    final b = table[left + 1];
    return (a.$1 + (b.$1 - a.$1) * fraction, a.$2 + (b.$2 - a.$2) * fraction);
  }

  static (double, double, Offset, double) _rseOctant(
    double axis,
    double radius,
  ) {
    if (radius <= 1e-3) return (0.0, 0.0, Offset.zero, 0.0);
    final (n, xJOverA) = _rseNAndXj(2.0 * axis / radius);
    final xJ = xJOverA * axis;
    final yJ =
        math
            .pow(math.max(1.0 - math.pow(xJOverA, n).toDouble(), 0.0), 1.0 / n)
            .toDouble() *
        axis;
    final tanPhi = math.pow(xJ / math.max(yJ, 1e-6), n - 1.0).toDouble();
    final d = (xJ - tanPhi * yJ) / (1.0 - tanPhi);
    final gap = (1.0 - math.cos(math.pi / 4.0)) * radius;
    final circleRadius = (axis - d - gap) * math.sqrt2;
    final pointJ = Offset(xJ, yJ);
    final pointM = Offset(axis - gap, axis - gap);
    final chord = pointM - pointJ;
    final midpoint = (pointJ + pointM) / 2.0;
    final perpendicular = Offset(-chord.dy, chord.dx);
    final perpendicularLength = perpendicular.distance;
    final halfChord = chord.distance / 2.0;
    final centerDistance = math.sqrt(
      math.max(circleRadius * circleRadius - halfChord * halfChord, 0.0),
    );
    final circleCenter = perpendicularLength <= 1e-6
        ? midpoint
        : midpoint - perpendicular * (centerDistance / perpendicularLength);
    final fromM = pointM - circleCenter;
    final fromJ = pointJ - circleCenter;
    final span = math
        .atan2(
          fromM.dx * fromJ.dy - fromM.dy * fromJ.dx,
          fromM.dx * fromJ.dx + fromM.dy * fromJ.dy,
        )
        .abs();
    return (n, span, circleCenter, circleRadius);
  }

  /// 为一次绘制取 shader：`pass` 0 内阴影、1 高光、2 轮廓。
  ///
  /// 实例按影响画面的全部参数分键缓存，命中时不再新建、也不再写 uniform；键里少
  /// 一项就会让高光落到别的位置，所以分键只在 [_SurfaceShaderKey] 一处做。
  ///
  /// 三个强度各用自己的一档，而不是共用一个绝对步长：步长按内阴影的量级（0.001）
  /// 取，对 2.4 上下的高光就是千分之零点四，等于没分档；按高光的量级取，内阴影又会
  /// 跳着变。分档粗细决定了缓存能不能兜住连续变化的调用方——分段控件的滑块拖动时
  /// 每帧换一个强度，分得太细时每帧都是一个新键，缓存只多一次查表，还会把别的表面
  /// 挤出去；按现在的档位，一次拖动落进几十个键，再次拖动全部命中。
  static FragmentShader? shader({
    required Size size,
    required double radius,
    required double pixelRatio,
    required int pass,
    Offset? origin,
    double glint = 0,
    double contour = 0,
    double bevel = 0,
  }) {
    final program = _program;
    if (program == null || size.isEmpty) return null;
    final key = _SurfaceShaderKey(
      size: size,
      radius: radius,
      pixelRatio: pixelRatio,
      pass: pass,
      glint: glint,
      contour: contour,
      bevel: bevel,
      center: origin ?? Offset(size.width / 2, size.height / 2),
    );
    final cached = _shaders.remove(key);
    if (cached != null) {
      _shaders[key] = cached;
      return cached;
    }

    // 一律写键里取整后的值，命中与未命中的结果因此完全一致。
    final resolvedRadius = key.radiusValue;
    final shader = program.fragmentShader()
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, resolvedRadius)
      ..setFloat(3, key.pixelRatio > 0 ? 1 / key.pixelRatioValue : 1)
      ..setFloat(4, pass.toDouble())
      ..setFloat(5, key.glintValue)
      ..setFloat(6, key.contourValue)
      ..setFloat(7, key.bevelValue)
      ..setFloat(8, 0)
      ..setFloat(9, 1)
      ..setFloat(22, key.centerXValue)
      ..setFloat(23, key.centerYValue);
    final rse = rseParameters(size, resolvedRadius);
    for (var i = 0; i < rse.length; i++) {
      shader.setFloat(10 + i, rse[i]);
    }
    if (_shaders.length >= _maxShaderEntries) {
      _shaders.remove(_shaders.keys.first);
    }
    _shaders[key] = shader;
    return shader;
  }

  /// 缓存键里几何量（圆角、像素比、中心点）的取整单位：1/64 逻辑点远小于一个像素。
  static const double _geometryStep = 64;

  /// 缓存键里高光的取整单位：0.01，相对 2.4 上下是千分之四。
  static const double _glintStep = 100;

  /// 缓存键里暗色轮廓的取整单位：0.005。
  static const double _contourStep = 200;

  /// 缓存键里顶壁内阴影的取整单位：0.001，相对 0.036 是百分之三。
  static const double _bevelStep = 1000;

  /// 同时留存的实例上限。底栏胶囊与分段滑块各按深浅两套外观、每套几十个强度档位
  /// 占满之后还有余量留给顶栏、短提示、菜单与面板，256 项的量级是几十 KB。
  static const int _maxShaderEntries = 256;

  /// 着色器实例缓存，按最近使用淘汰。
  static final LinkedHashMap<_SurfaceShaderKey, FragmentShader> _shaders =
      LinkedHashMap();

  /// 当前留存的实例数，供用例核对缓存没有按帧增长。
  @visibleForTesting
  static int get cachedShaderCount => _shaders.length;

  /// 清空缓存，供用例从空状态开始核算档位。
  @visibleForTesting
  static void clearShaderCache() => _shaders.clear();
}

/// 切面着色器的缓存键：影响画面结果的每一项都在这里，其余地方不再判重。
///
/// 尺寸决定着色器里的超椭圆几何，圆角、像素比与中心点决定轮廓与线宽，`pass` 决定
/// 画的是内阴影、加色高光还是暗色轮廓，三个强度是每帧可能变化的 uniform。
@immutable
class _SurfaceShaderKey {
  _SurfaceShaderKey({
    required this.size,
    required double radius,
    required double pixelRatio,
    required this.pass,
    required double glint,
    required double contour,
    required double bevel,
    required Offset center,
  }) : radius = (radius * ZhixinGlassSurface._geometryStep).round(),
       pixelRatio = (pixelRatio * ZhixinGlassSurface._geometryStep).round(),
       glint = (glint * ZhixinGlassSurface._glintStep).round(),
       contour = (contour * ZhixinGlassSurface._contourStep).round(),
       bevel = (bevel * ZhixinGlassSurface._bevelStep).round(),
       centerX = (center.dx * ZhixinGlassSurface._geometryStep).round(),
       centerY = (center.dy * ZhixinGlassSurface._geometryStep).round();

  final Size size;
  final int radius;
  final int pixelRatio;
  final int pass;
  final int glint;
  final int contour;
  final int bevel;
  final int centerX;
  final int centerY;

  double get radiusValue => radius / ZhixinGlassSurface._geometryStep;
  double get pixelRatioValue => pixelRatio / ZhixinGlassSurface._geometryStep;
  double get glintValue => glint / ZhixinGlassSurface._glintStep;
  double get contourValue => contour / ZhixinGlassSurface._contourStep;
  double get bevelValue => bevel / ZhixinGlassSurface._bevelStep;
  double get centerXValue => centerX / ZhixinGlassSurface._geometryStep;
  double get centerYValue => centerY / ZhixinGlassSurface._geometryStep;

  @override
  bool operator ==(Object other) =>
      other is _SurfaceShaderKey &&
      other.size == size &&
      other.radius == radius &&
      other.pixelRatio == pixelRatio &&
      other.pass == pass &&
      other.glint == glint &&
      other.contour == contour &&
      other.bevel == bevel &&
      other.centerX == centerX &&
      other.centerY == centerY;

  @override
  int get hashCode => Object.hash(
    size,
    radius,
    pixelRatio,
    pass,
    glint,
    contour,
    bevel,
    centerX,
    centerY,
  );
}

/// 悬浮液态玻璃容器：负责纯净外投影、顶壁内阴影、背景毛玻璃采样与面层换算、切面
/// 高光与暗色轮廓；系统减少透明度或高对比度时自动退回实色卡片。
class ZhixinLiquidGlass extends StatelessWidget {
  const ZhixinLiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = kPillRadius,
    this.borderColorOverride,
    this.borderWidth = 1.0,
    this.subtleShadow = false,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final Color? borderColorOverride;
  final double borderWidth;
  final bool subtleShadow;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = context.isLight;
    final reduceTransparency = context.reduceTransparency;
    final direction = Directionality.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final shortSide = constraints.biggest.shortestSide.isFinite
            ? constraints.biggest.shortestSide
            : 94.0;
        final clipped = ClipRSuperellipse(
          borderRadius: borderRadius,
          child: reduceTransparency
              ? DecoratedBox(
                  decoration: BoxDecoration(color: theme.colors.card),
                  child: child,
                )
              : Stack(
                  children: [
                    // 顶壁内阴影画在面层换算之前：它只压缩透射进来的光，玻璃自己的
                    // 自发光在换算时才叠上去，顶缘因此不会变成一块灰。
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: ZhixinGlassBevelPainter(
                            borderRadius: borderRadius,
                            textDirection: direction,
                            pixelRatio: MediaQuery.devicePixelRatioOf(context),
                          ),
                        ),
                      ),
                    ),
                    ZhixinGlass.backdropFilter(
                      context,
                      filter: ZhixinGlass.filterFor(
                        light: light,
                        shortSide: shortSide,
                      ),
                      child: child,
                    ),
                  ],
                ),
        );

        return CustomPaint(
          painter: ZhixinGlassShadowPainter(
            borderRadius: borderRadius,
            textDirection: direction,
            light: light,
            reduceTransparency: reduceTransparency,
            subtle: subtleShadow,
          ),
          // 高光与轮廓叠在面层之上、不参与裁剪：高光跨在轮廓线上、轮廓压在轮廓之外，
          // 玻璃的形状不因描边缩小，边缘也不会出现亮线里面再镶一道暗边。
          child: Stack(
            children: [
              clipped,
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: ZhixinGlassChromePainter(
                      borderRadius: borderRadius,
                      textDirection: direction,
                      light: light,
                      reduceTransparency: reduceTransparency,
                      solidBorderColor:
                          borderColorOverride ?? theme.colors.outlineVariant,
                      borderColorOverride: borderColorOverride,
                      strokeWidth: borderWidth,
                      pixelRatio: MediaQuery.devicePixelRatioOf(context),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 顶壁内阴影：从顶缘往里压一层很淡的暗，越往里越淡，底壁只有一半。
///
/// 这一层画在面层换算之前，压的是背景而不是玻璃面：换算时自发光再叠上去，所以它只
/// 削减透射进来的光，玻璃本身的亮度不受影响。强度按参考实现取 0.036，短边越大越
/// 明显（最多 1.875 倍），方向性 0.5 让底壁只留一半；着色器可用时按像素法线算，
/// 否则退回上下两条三段渐变。
class ZhixinGlassBevelPainter extends CustomPainter {
  const ZhixinGlassBevelPainter({
    required this.borderRadius,
    required this.textDirection,
    this.pixelRatio = 1,
  });

  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final double pixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final shortSide = size.shortestSide;
    if (shortSide < ZhixinGlass.bevelMinShortSide) return;
    final resolved = borderRadius.resolve(textDirection);

    final progress = _smoothstep(
      ZhixinGlass.bevelDepth * 3.5,
      ZhixinGlass.bevelDepth * 5.0,
      shortSide * 0.5,
    );
    final energy = 1 + (ZhixinGlass.bevelEnergyMax - 1) * progress;
    final strength = ZhixinGlass.bevelStrength * energy;
    if (strength <= 0) return;

    if (ZhixinGlassSurface.available) {
      final shader = ZhixinGlassSurface.shader(
        size: size,
        radius: resolved.topLeft.x,
        pixelRatio: pixelRatio,
        pass: 0,
        bevel: strength,
      );
      if (shader != null) {
        canvas.drawRect(rect, Paint()..shader = shader);
        return;
      }
    }

    final silhouette = resolved.toRSuperellipse(rect);
    final offset = ZhixinGlass.bevelOffset;
    final band = 2 * offset + ZhixinGlass.bevelDepth;
    if (band <= 0) return;

    final top = Rect.fromLTWH(0, 0, size.width, band);
    final bottom = Rect.fromLTWH(0, size.height - band, size.width, band);
    final peak = ((1.5 * offset) / band).clamp(0.0, 0.9);

    canvas.save();
    canvas.clipRSuperellipse(silhouette);
    canvas.drawRect(
      top,
      Paint()
        ..shader = _bandGradient(
          strength: strength,
          peak: peak,
          reversed: false,
        ).createShader(top),
    );
    canvas.drawRect(
      bottom,
      Paint()
        ..shader = _bandGradient(
          // 底壁朝着背面，方向性 0.5 只留一半。
          strength: strength * (1 - ZhixinGlass.bevelDirectionality),
          peak: peak,
          reversed: true,
        ).createShader(bottom),
    );
    canvas.restore();
  }

  LinearGradient _bandGradient({
    required double strength,
    required double peak,
    required bool reversed,
  }) {
    final zero = const Color(0xFF000000).withValues(alpha: 0);
    final tint = const Color(0xFF000000)
        .withValues(alpha: strength.clamp(0.0, 1.0));
    return LinearGradient(
      begin: reversed ? Alignment.bottomCenter : Alignment.topCenter,
      end: reversed ? Alignment.topCenter : Alignment.bottomCenter,
      colors: [zero, tint, zero],
      stops: [0.0, peak, 1.0],
    );
  }

  static double _smoothstep(double edge0, double edge1, double value) {
    final t = ((value - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  @override
  bool shouldRepaint(covariant ZhixinGlassBevelPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.pixelRatio != pixelRatio;
}

/// 悬浮玻璃的切面：顶壁与底壁的加色高光、外缘的暗色轮廓，以及可选的实色描边。
///
/// 高光按加色光画：参考实现把 1.6 的亮度按 0.151 的权重加到面上，落成 SDR 就是一层
/// 白，白面上自然看不出来，透出深色内容的边上才亮起来。柔光不是单独一层，而是高光
/// 同一条线的 0.21 倍、铺到四倍宽。轮廓强度 0.43，顶壁与底壁让给高光（0.43 乘
/// 0.23），两侧最重。着色器可用时按像素法线逐点算，否则退回按上下壁的线性渐变。
class ZhixinGlassChromePainter extends CustomPainter {
  const ZhixinGlassChromePainter({
    required this.borderRadius,
    required this.textDirection,
    required this.light,
    required this.reduceTransparency,
    required this.solidBorderColor,
    this.borderColorOverride,
    this.strokeWidth = 1.0,
    this.strength = 1.0,
    this.pixelRatio = 1,
  });

  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final bool light;
  final bool reduceTransparency;
  final Color solidBorderColor;
  final Color? borderColorOverride;
  final double strokeWidth;

  /// 切面的整体强度；拖动浮起时略微增强。
  final double strength;

  /// 一个逻辑点对应的物理像素数，用来把线宽换算到像素。
  final double pixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final resolved = borderRadius.resolve(textDirection);
    final silhouette = resolved.toRSuperellipse(rect);

    if (reduceTransparency) {
      canvas.drawRSuperellipse(
        silhouette,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..color = borderColorOverride ?? solidBorderColor,
      );
      return;
    }

    // 给了描边（如输入条聚焦）时由它接管轮廓，不再并排画两条线。
    final showContour = borderColorOverride == null;

    final painted =
        ZhixinGlassSurface.available && _paintShader(canvas, rect, resolved);

    // 外缘的暗色轮廓：压在轮廓之外，深色下是玻璃与亮背景之间那道暗边。这一圈用
    // Skia 描边：线宽固定，不需要逐像素距离，省一遍铺满玻璃的着色器绘制，圆角处
    // 也不会断开。
    if (showContour) {
      canvas.drawRSuperellipse(
        resolved.toRSuperellipse(rect.inflate(ZhixinGlass.contourWidth / 2)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = ZhixinGlass.contourWidth
          ..shader = _contourGradient().createShader(rect),
      );
    }
    if (painted) {
      _paintOverride(canvas, rect, resolved);
      return;
    }

    // 高光：先铺四倍宽的柔光，再压 1.2 宽的主线。两条线都是加色的，白面与浅面上
    // 看不出来，压在深色内容上才亮。
    final bleedWidth = ZhixinGlass.glintWidth * ZhixinGlass.glintBleedReach;
    final amount = ZhixinGlass.glintAmount * strength * ZhixinGlass.glintBleed;
    canvas.drawRSuperellipse(
      resolved.toRSuperellipse(rect.deflate(bleedWidth / 2)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = bleedWidth
        ..blendMode = BlendMode.plus
        ..shader = _glintGradient(amount).createShader(rect),
    );
    canvas.drawRSuperellipse(
      silhouette,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = ZhixinGlass.glintWidth
        ..blendMode = BlendMode.plus
        ..shader = _glintGradient(ZhixinGlass.glintAmount * strength)
            .createShader(rect),
    );

    _paintOverride(canvas, rect, resolved);
  }

  /// 着色器路径：只画加色高光，外缘轮廓交给 Skia 描边。
  bool _paintShader(Canvas canvas, Rect rect, BorderRadius resolved) {
    final glint = ZhixinGlassSurface.shader(
      size: rect.size,
      radius: resolved.topLeft.x,
      pixelRatio: pixelRatio,
      pass: 1,
      glint: ZhixinGlass.glintShaderWeight(light: light) * strength,
    );
    if (glint == null) return false;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = glint
        ..blendMode = BlendMode.plus,
    );
    return true;
  }

  /// 聚焦等临时状态用一条主题色描边标出来；切面照旧，不整层换成实色边。
  void _paintOverride(Canvas canvas, Rect rect, BorderRadius resolved) {
    final override = borderColorOverride;
    if (override == null) return;
    canvas.drawRSuperellipse(
      resolved.toRSuperellipse(rect.deflate(strokeWidth / 2)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..color = override,
    );
  }

  /// 上下两壁的加色高光：顶壁与底壁同亮，越过两侧渐隐。
  ///
  /// 参考实现里高光按法线与光的夹角从两侧淡出；这里用 0.14 与 0.86 两个停点取同样的
  /// 线性淡出，小控件上亮线只留在上下两条边上，两侧不会被带成全亮的一圈。
  LinearGradient _glintGradient(double amount) {
    final light = const Color(0xFFFFFFFF)
        .withValues(alpha: amount.clamp(0.0, 1.0));
    final zero = const Color(0xFFFFFFFF).withValues(alpha: 0);
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [light, zero, zero, light],
      stops: const [0.0, 0.14, 0.86, 1.0],
    );
  }

  /// 压在高光消失处的暗色轮廓：两侧最重，顶壁与底壁让给高光。
  LinearGradient _contourGradient() {
    final side = (ZhixinGlass.contourStrength * strength).clamp(0.0, 1.0);
    final end = (side * (1 - ZhixinGlass.contourDirectionality)).clamp(
      0.0,
      1.0,
    );
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        const Color(0xFF000000).withValues(alpha: end),
        const Color(0xFF000000).withValues(alpha: side),
        const Color(0xFF000000).withValues(alpha: side),
        const Color(0xFF000000).withValues(alpha: end),
      ],
      stops: const [0.0, 0.3, 0.7, 1.0],
    );
  }

  @override
  bool shouldRepaint(covariant ZhixinGlassChromePainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.light != light ||
      oldDelegate.reduceTransparency != reduceTransparency ||
      oldDelegate.solidBorderColor != solidBorderColor ||
      oldDelegate.borderColorOverride != borderColorOverride ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.strength != strength ||
      oldDelegate.pixelRatio != pixelRatio;
}

/// 纯净外投影画笔：挖空容器内部，只在外围绘制柔和多层悬浮阴影。
class ZhixinGlassShadowPainter extends CustomPainter {
  const ZhixinGlassShadowPainter({
    required this.borderRadius,
    required this.textDirection,
    required this.light,
    required this.reduceTransparency,
    this.subtle = false,
  });

  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final bool light;
  final bool reduceTransparency;
  final bool subtle;

  static const int _maxCacheEntries = 64;
  static final LinkedHashMap<
    (Size, BorderRadius, TextDirection, bool, bool, bool),
    _CachedShadowGeometry
  >
  _cache = LinkedHashMap();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final key = (
      size,
      borderRadius,
      textDirection,
      light,
      reduceTransparency,
      subtle,
    );
    var entry = _cache.remove(key);
    if (entry == null) {
      final rect = Offset.zero & size;
      final rse = borderRadius.resolve(textDirection).toRSuperellipse(rect);
      final shadows = ZhixinGlass.outerShadows(
        light: light,
        reduceTransparency: reduceTransparency,
        subtle: subtle,
      );
      var maxExtent = 0.0;
      for (final shadow in shadows) {
        final extent =
            shadow.blurRadius * 2 +
            shadow.spreadRadius.abs() +
            math.max(shadow.offset.dx.abs(), shadow.offset.dy.abs());
        if (extent > maxExtent) maxExtent = extent;
      }
      final clipPath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rect.inflate(maxExtent + 8))
        ..addRSuperellipse(rse);
      final layers = [
        for (final shadow in shadows)
          (rse: rse.shift(shadow.offset), paint: shadow.toPaint()),
      ];
      entry = _CachedShadowGeometry(clipPath: clipPath, layers: layers);
      if (_cache.length >= _maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
    }
    _cache[key] = entry;

    canvas.save();
    canvas.clipPath(entry.clipPath);
    for (final layer in entry.layers) {
      canvas.drawRSuperellipse(layer.rse, layer.paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant ZhixinGlassShadowPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.light != light ||
      oldDelegate.reduceTransparency != reduceTransparency ||
      oldDelegate.subtle != subtle;
}

class _CachedShadowGeometry {
  const _CachedShadowGeometry({required this.clipPath, required this.layers});

  final Path clipPath;
  final List<({RSuperellipse rse, Paint paint})> layers;
}

/// 供 [forui.FPopover] 等只接受 [Decoration] 的容器使用的液态玻璃装饰。
class ZhixinGlassDecoration extends Decoration {
  const ZhixinGlassDecoration({
    required this.cardColor,
    required this.solidBorderColor,
    required this.light,
    required this.reduceTransparency,
    required this.borderRadius,
    this.subtleShadow = false,
    this.frosted = false,
    this.solidity = 0.80,
  });

  final Color cardColor;
  final Color solidBorderColor;
  final bool light;
  final bool reduceTransparency;
  final BorderRadius borderRadius;
  final bool subtleShadow;
  final bool frosted;

  /// 卡片色纱的实底不透明度，默认 0.80，与磨砂底面的上缘同一档；低于 0.7 时底色
  /// 会明显透上来，内阴影按控制层的写法补回，免得面板的顶缘变成一条平白边。
  final double solidity;

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) {
    final rse = borderRadius
        .resolve(textDirection)
        .toRSuperellipse(rect)
        .deflate(0.5);
    return Path()..addRSuperellipse(rse);
  }

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _ZhixinGlassBoxPainter(this);

  @override
  Decoration? lerpFrom(Decoration? a, double t) {
    if (a is ZhixinGlassDecoration) {
      return ZhixinGlassDecoration(
        cardColor: Color.lerp(a.cardColor, cardColor, t) ?? cardColor,
        solidBorderColor:
            Color.lerp(a.solidBorderColor, solidBorderColor, t) ??
            solidBorderColor,
        light: t < 0.5 ? a.light : light,
        reduceTransparency: t < 0.5 ? a.reduceTransparency : reduceTransparency,
        borderRadius:
            BorderRadius.lerp(a.borderRadius, borderRadius, t) ?? borderRadius,
        subtleShadow: t < 0.5 ? a.subtleShadow : subtleShadow,
        frosted: t < 0.5 ? a.frosted : frosted,
        solidity: a.solidity + (solidity - a.solidity) * t,
      );
    }
    return super.lerpFrom(a, t);
  }

  @override
  Decoration? lerpTo(Decoration? b, double t) {
    if (b is ZhixinGlassDecoration) return b.lerpFrom(this, t);
    return super.lerpTo(b, t);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ZhixinGlassDecoration &&
          cardColor == other.cardColor &&
          solidBorderColor == other.solidBorderColor &&
          light == other.light &&
          reduceTransparency == other.reduceTransparency &&
          borderRadius == other.borderRadius &&
          subtleShadow == other.subtleShadow &&
          frosted == other.frosted &&
          solidity == other.solidity);

  @override
  int get hashCode => Object.hash(
    cardColor,
    solidBorderColor,
    light,
    reduceTransparency,
    borderRadius,
    subtleShadow,
    frosted,
    solidity,
  );
}

class _ZhixinGlassBoxPainter extends BoxPainter {
  const _ZhixinGlassBoxPainter(this.decoration);

  final ZhixinGlassDecoration decoration;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null || size.isEmpty) return;
    final rect = offset & size;
    final direction = configuration.textDirection ?? TextDirection.ltr;
    final rse = decoration.borderRadius
        .resolve(direction)
        .toRSuperellipse(rect);

    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    ZhixinGlassShadowPainter(
      borderRadius: decoration.borderRadius,
      textDirection: direction,
      light: decoration.light,
      reduceTransparency: decoration.reduceTransparency,
      subtle: decoration.subtleShadow,
    ).paint(canvas, size);
    canvas.restore();

    // 面层：没磨砂的浮层也压一层卡片色。菜单与下拉要比控制层更实，背后滚动的正文
    // 只能当底色透上来：面层换算保住边角的透光与明暗，卡片色保证行与行的对比度；
    // 磨砂的（压在模态遮罩上的长按卡片）直接用同一份磨砂渐变底面。
    if (decoration.reduceTransparency) {
      canvas.save();
      canvas.clipRSuperellipse(rse);
      canvas.drawRect(rect, Paint()..color = decoration.cardColor);
      canvas.restore();
    } else {
      // 纱薄到能看见底色时，顶壁内阴影要补回来：它压的是底色而不是卡片。
      if (decoration.solidity < 0.7) {
        ZhixinGlassBevelPainter(
          borderRadius: decoration.borderRadius,
          textDirection: direction,
          pixelRatio: configuration.devicePixelRatio ?? 1,
        ).paint(canvas, size);
      }
      final solidity = decoration.solidity;
      canvas.save();
      canvas.clipRSuperellipse(rse);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = decoration.frosted
              ? ZhixinGlass.frostedGradient(
                  cardColor: decoration.cardColor,
                  light: decoration.light,
                ).createShader(rect)
              : LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    decoration.cardColor.withValues(
                      alpha: (solidity + 0.04).clamp(0.0, 1.0),
                    ),
                    decoration.cardColor.withValues(
                      alpha: solidity.clamp(0.0, 1.0),
                    ),
                  ],
                ).createShader(rect),
      );
      canvas.restore();
    }

    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    if (!decoration.reduceTransparency) {
      ZhixinGlassChromePainter(
        borderRadius: decoration.borderRadius,
        textDirection: direction,
        light: decoration.light,
        reduceTransparency: false,
        solidBorderColor: decoration.solidBorderColor,
        pixelRatio:
            configuration.devicePixelRatio ??
            WidgetsBinding
                .instance
                .platformDispatcher
                .views
                .first
                .devicePixelRatio,
      ).paint(canvas, size);
    }
    canvas.restore();
  }
}

/// 等宽液态滑块物理引擎，由悬浮底栏与页内分段控件共用。
///
/// 管理连续槽位坐标（含临界阻尼弹簧落位与松手速度延续）、拖动浮起放大进度、
/// 横向速度拉伸因子与边缘橡皮筋阻尼。
class ZhixinSlotSliderController {
  ZhixinSlotSliderController({
    required TickerProvider vsync,
    required int initialIndex,
    required this.countProvider,
    required this.indexProvider,
    required this.contextProvider,
    required this.onChange,
    this.overscrollLimit = 0.18,
    this.maxOverscrollPx,
    this.flingVelocity = 260.0,
    this.onDragStateChanged,
  }) : _position = AnimationController.unbounded(
         vsync: vsync,
         value: initialIndex.toDouble(),
       ),
       _lift = AnimationController(
         vsync: vsync,
         duration: const Duration(milliseconds: 120),
         reverseDuration: const Duration(milliseconds: 150),
         value: 0.0,
       ),
       _lastHapticSlot = initialIndex,
       _targetSlot = initialIndex {
    _position.addListener(_onPositionChanged);
  }

  final int Function() countProvider;
  final int Function() indexProvider;
  final BuildContext Function() contextProvider;
  final ValueChanged<int> onChange;
  final VoidCallback? onDragStateChanged;

  final double overscrollLimit;
  final double? maxOverscrollPx;
  final double flingVelocity;

  final AnimationController _position;
  final AnimationController _lift;

  double _stretch = 0.0;
  bool _dragging = false;
  int _dragStartSlot = 0;
  double _grabOffset = 0.0;
  int _lastHapticSlot = 0;
  int _targetSlot;
  List<double> _lastFocus = const [];
  List<double> _focusCaps = const [];
  double? _animatingTarget;
  bool _disposed = false;

  Animation<double> get position => _position;
  Animation<double> get lift => _lift;
  double get stretch => _stretch;
  bool get dragging => _dragging;

  static double _proximityFocus(int slot, double pos) {
    final distance = (pos - slot).abs().clamp(0.0, 1.0);
    return 1.0 - Curves.easeOut.transform(distance);
  }

  void _ensureSlotState(int count) {
    if (_lastFocus.length == count) return;
    final pos = _position.value;
    _lastFocus = [for (var i = 0; i < count; i++) _proximityFocus(i, pos)];
    _focusCaps = List<double>.of(_lastFocus);
  }

  void _onPositionChanged() {
    final count = countProvider();
    _ensureSlotState(count);
    final pos = _position.value;
    if (_dragging) {
      for (var i = 0; i < count; i++) {
        final focus = _proximityFocus(i, pos);
        _lastFocus[i] = focus;
        _focusCaps[i] = focus;
      }
      return;
    }
    for (var i = 0; i < count; i++) {
      final raw = _proximityFocus(i, pos);
      final focus = i == _targetSlot ? raw : math.min(raw, _focusCaps[i]);
      _lastFocus[i] = focus;
      if (i != _targetSlot) {
        _focusCaps[i] = focus;
      }
    }
  }

  void _setTransitionTarget(int target) {
    final count = countProvider();
    _ensureSlotState(count);
    _targetSlot = target;
    for (var i = 0; i < count; i++) {
      _focusCaps[i] = _lastFocus[i];
    }
  }

  /// 当前槽位的高亮进度 `[0, 1]`。
  ///
  /// 拖动期间各槽位随胶囊实时插值；非拖动切栏时只让目标槽位随胶囊靠近渐亮，
  /// 其余槽位至多从离开时已有的高亮渐暗，跨过中间槽位时不额外点亮。
  double focusOf(int index) {
    final count = countProvider();
    _ensureSlotState(count);
    if (index < 0 || index >= count) return 0.0;
    final raw = _proximityFocus(index, _position.value);
    if (_dragging || index == _targetSlot) return raw;
    return math.min(raw, _focusCaps[index]);
  }

  void syncIndex(int newIndex, int oldIndex) {
    final maxSlot = math.max(0, countProvider() - 1).toDouble();
    if (!_dragging && newIndex != oldIndex) {
      final target = newIndex.toDouble();
      if (_targetSlot != newIndex) {
        _setTransitionTarget(newIndex);
      }
      if (!(_position.isAnimating && _animatingTarget == target)) {
        _animateToSlot(target);
      }
    } else if (_position.value > maxSlot) {
      _position.value = maxSlot;
    }
  }

  void _animateToSlot(double target, {double velocitySlotsPerSecond = 0.0}) {
    _animatingTarget = target;
    final context = contextProvider();
    final duration = context.motionOf(const ZhixinMotion().spring);
    if (duration == Duration.zero) {
      _position.value = target;
      return;
    }
    final simulation = SpringSimulation(
      const ZhixinMotion().flexSpringDescription,
      _position.value,
      target,
      velocitySlotsPerSecond.clamp(-14.0, 14.0),
      snapToEnd: true,
    );
    _position.animateWith(simulation);
  }

  void _setLift(bool active) {
    final reduce = contextProvider().reduceMotion;
    if (reduce) {
      _lift.value = active ? 1.0 : 0.0;
      return;
    }
    if (active) {
      _lift.forward();
    } else {
      _lift.reverse();
    }
  }

  double _rawSlotForDx(double dx, double trackWidth) {
    final count = countProvider();
    final slotWidth = trackWidth / count;
    if (slotWidth <= 0) return indexProvider().toDouble();
    final isRtl = Directionality.of(contextProvider()) == TextDirection.rtl;
    final x = isRtl ? trackWidth - dx : dx;
    return x / slotWidth - 0.5;
  }

  double _effectiveOverscrollLimit(double trackWidth) {
    final count = countProvider();
    final maxPx = maxOverscrollPx;
    if (maxPx == null || trackWidth <= 0 || count <= 0) {
      return overscrollLimit;
    }
    final slotWidth = trackWidth / count;
    if (slotWidth <= 0) return overscrollLimit;
    return math.min(overscrollLimit, maxPx / slotWidth);
  }

  double _applyRubberBand(double raw, double trackWidth) {
    final maxSlot = (countProvider() - 1).toDouble();
    final limit = _effectiveOverscrollLimit(trackWidth);
    if (limit <= 0) return raw.clamp(0.0, maxSlot);
    if (raw < 0) {
      final excess = -raw;
      return -limit * (1 - math.exp(-excess / limit));
    }
    if (raw > maxSlot) {
      final excess = raw - maxSlot;
      return maxSlot + limit * (1 - math.exp(-excess / limit));
    }
    return raw;
  }

  /// 手指一按就抬起胶囊，不必等横向拖动识别；抬起后拖动仍然连续跟手。
  void press(bool active) {
    if (_dragging) return;
    _setLift(active);
  }

  /// 按下的位置落在当前选中项上时才抬起胶囊。
  ///
  /// 胶囊画在选中项下面，按别的项也把它放大，看起来像按错了按钮；抬起只留给真正
  /// 按住的那一枚，按别处与拖动分别交给点击与 [handleDragStart]。
  void pressAt(Offset localPosition, double trackWidth) {
    final count = countProvider();
    final selected = indexProvider();
    if (selected < 0 || count <= 0 || trackWidth <= 0) return;
    final slotWidth = trackWidth / count;
    if (slotWidth <= 0) return;
    final isRtl = Directionality.of(contextProvider()) == TextDirection.rtl;
    final x = isRtl ? trackWidth - localPosition.dx : localPosition.dx;
    if ((x / slotWidth).floor() == selected) press(true);
  }

  void handleDragStart(DragStartDetails details, double trackWidth) {
    final count = countProvider();
    if (count <= 1 || trackWidth <= 0) return;
    _position.stop();
    final touchSlot = _rawSlotForDx(details.localPosition.dx, trackWidth);
    final diff = touchSlot - _position.value;
    // 手指落在当前胶囊附近时保留抓握偏移，避免首帧突跳；落在远处则直接吸附到手指。
    _grabOffset = diff.abs() <= 0.65 ? diff : 0.0;
    _dragStartSlot = indexProvider();
    _lastHapticSlot = _position.value.round().clamp(0, count - 1);
    _dragging = true;
    _stretch = 0.0;
    _onPositionChanged();
    onDragStateChanged?.call();
    _setLift(true);
    if (_grabOffset == 0.0) {
      _updateDragPosition(touchSlot, trackWidth);
    }
  }

  void handleDragUpdate(DragUpdateDetails details, double trackWidth) {
    final count = countProvider();
    if (!_dragging || trackWidth <= 0 || count <= 1) return;
    final touchSlot = _rawSlotForDx(details.localPosition.dx, trackWidth);
    final raw = touchSlot - _grabOffset;
    // 拖动距离拉开后逐步衰减抓握偏移，手指指到哪里胶囊就居中到哪里。
    _grabOffset *= 0.82;
    final slotWidth = trackWidth / count;
    final deltaSlots = slotWidth > 0 ? details.delta.dx / slotWidth : 0.0;
    _stretch = (_stretch * 0.65 + deltaSlots * 2.2).clamp(-1.0, 1.0);
    _updateDragPosition(raw, trackWidth);
  }

  void _updateDragPosition(double rawSlot, double trackWidth) {
    final count = countProvider();
    final next = _applyRubberBand(rawSlot, trackWidth);
    _position.value = next;
    final nearest = next.round().clamp(0, count - 1);
    if (nearest != _lastHapticSlot) {
      _lastHapticSlot = nearest;
      ZhixinHaptics.selection();
    }
  }

  void handleDragEnd(DragEndDetails details, double trackWidth) {
    if (!_dragging) return;
    final count = countProvider();
    final currentIndex = indexProvider();
    final slotWidth = trackWidth / count;
    final isRtl = Directionality.of(contextProvider()) == TextDirection.rtl;
    final velocityPx = isRtl
        ? -details.velocity.pixelsPerSecond.dx
        : details.velocity.pixelsPerSecond.dx;
    final velocitySlots = slotWidth > 0 ? velocityPx / slotWidth : 0.0;

    var target = _position.value.round().clamp(0, count - 1);
    if (velocityPx.abs() >= flingVelocity && target == _dragStartSlot) {
      target = (target + (velocityPx > 0 ? 1 : -1)).clamp(0, count - 1);
    }

    _dragging = false;
    _stretch = 0.0;
    onDragStateChanged?.call();
    _setLift(false);
    _setTransitionTarget(target);
    _animateToSlot(target.toDouble(), velocitySlotsPerSecond: velocitySlots);

    if (target != currentIndex) {
      onChange(target);
      _scheduleReconcile(target);
    }
  }

  void handleDragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _stretch = 0.0;
    onDragStateChanged?.call();
    _setLift(false);
    final target = indexProvider();
    _setTransitionTarget(target);
    _animateToSlot(target.toDouble());
  }

  void handleTap(int index) {
    final current = indexProvider();
    if (index != current || _targetSlot != index) {
      _setTransitionTarget(index);
      _animateToSlot(index.toDouble());
    }
    onChange(index);
    if (index != current) {
      _scheduleReconcile(index);
    }
  }

  void _scheduleReconcile(int target) {
    // 调用方如果未接管这次切换（index 仍停在旧值），下一帧自动弹回原位。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || _dragging) return;
      final actual = indexProvider();
      if (actual != target && _animatingTarget == target.toDouble()) {
        _setTransitionTarget(actual);
        _animateToSlot(actual.toDouble());
      }
    });
  }

  void dispose() {
    _disposed = true;
    _position.removeListener(_onPositionChanged);
    _position.dispose();
    _lift.dispose();
  }
}

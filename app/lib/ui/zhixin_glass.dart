import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' show ColorFilter, ImageFilter, PathFillType, PictureRecorder;

import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';

/// 悬浮控制层的 Apple Liquid Glass 材质令牌与基础原语。
///
/// 玻璃材质仅用于悬浮在内容之上的控制层（底栏胶囊、顶栏悬浮按钮组、
/// 短提示、弹出菜单与讨论页输入胶囊），内容卡片与正文区保持纯白/纯黑
/// 高对比度。系统开启“减少动态效果”或“高对比度”时自动退回不透明实色表面。
class ZhixinGlass {
  const ZhixinGlass._();

  /// 背景毛玻璃高斯模糊半径。
  static const double blurSigma = 24.0;

  /// 轻微提升穿透玻璃的背景饱和度（1.16x），还原液态玻璃的光学通透感。
  static const List<double> _saturationMatrix = <double>[
    1.1259,
    -0.1144,
    -0.0115,
    0,
    0,
    -0.0341,
    1.0456,
    -0.0115,
    0,
    0,
    -0.0341,
    -0.1144,
    1.1485,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ];

  static const ColorFilter _saturationColorFilter = ColorFilter.matrix(
    _saturationMatrix,
  );

  /// 静态复用的光学液态玻璃滤镜，避免滚动或重绘期间逐帧重建高斯核。
  static final ImageFilter filter = ImageFilter.compose(
    outer: _saturationColorFilter,
    inner: ImageFilter.blur(
      sigmaX: blurSigma,
      sigmaY: blurSigma,
      tileMode: TileMode.clamp,
    ),
  );

  /// 模态遮罩（如长按快捷菜单）共享的背景模糊滤镜。
  static final ImageFilter modalBarrierFilter = ImageFilter.blur(
    sigmaX: 16,
    sigmaY: 16,
    tileMode: TileMode.clamp,
  );

  static ImageFilter _popoverBackgroundFilter(
    BuildContext _,
    double animation,
  ) => animatedFilter(animation);

  static ImageFilter Function(BuildContext, double)?
  _providePopoverBackgroundFilter() => _popoverBackgroundFilter;

  static ImageFilter Function(BuildContext, double)?
  _noPopoverBackgroundFilter() => null;

  static final List<ImageFilter?> _animatedFilters = List<ImageFilter?>.filled(
    25,
    null,
  );

  /// 浮层展开/收起过渡期间按档位缓存模糊半径，停稳后直接返回共享静态滤镜。
  static ImageFilter animatedFilter(double t) {
    final progress = t.clamp(0.0, 1.0);
    if (progress >= 0.999) return filter;
    final sigma = blurSigma * progress;
    if (sigma <= 0.01) {
      return _saturationColorFilter;
    }
    final bucket = (progress * 24).round().clamp(1, 23);
    return _animatedFilters[bucket] ??= ImageFilter.compose(
      outer: _saturationColorFilter,
      inner: ImageFilter.blur(
        sigmaX: blurSigma * (bucket / 24.0),
        sigmaY: blurSigma * (bucket / 24.0),
        tileMode: TileMode.clamp,
      ),
    );
  }

  /// 在祖先存在 [BackdropGroup] 时共享背景采样，否则使用独立 [BackdropFilter]。
  static Widget backdropFilter(
    BuildContext context, {
    ImageFilter? filter,
    required Widget child,
  }) {
    final resolved = filter ?? ZhixinGlass.filter;
    if (BackdropGroup.of(context) != null) {
      return BackdropFilter.grouped(filter: resolved, child: child);
    }
    return BackdropFilter(filter: resolved, child: child);
  }

  /// 玻璃面层的传递参数：面 = 自发光 + 透射率 × 背景亮度 + 色度增益 × (背景 − 亮度)。
  ///
  /// 这三项取自 iOS 27 常规玻璃的公开拟合值。深色玻璃因此不靠压暗背景成面，而是
  /// 把背景亮度收到约一半再叠一层近黑的自发光：亮处仍从玻璃里透出来，暗处落在
  /// 约 #202020；浅色玻璃则在浅色底上接近白、在深色内容上收到中灰。整块同一亮度
  /// 的灰板正是此前深色玻璃与实机差距最大的地方。
  static ({double emission, double transmittance, double chromaGain})
  faceTransfer({required bool light}) => light
      ? (emission: 0.400, transmittance: 0.5994, chromaGain: 1.169)
      : (emission: 0.1255, transmittance: 0.526, chromaGain: 1.005);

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
    final offset = face.emission * 255.0;
    return ColorFilter.matrix(<double>[
      chroma + red,
      green,
      blue,
      0,
      offset,
      red,
      chroma + green,
      blue,
      0,
      offset,
      red,
      green,
      chroma + blue,
      0,
      offset,
      0,
      0,
      0,
      1,
      0,
    ]);
  }

  static final ColorFilter _lightFaceMatrix = _faceColorFilter(light: true);
  static final ColorFilter _darkFaceMatrix = _faceColorFilter(light: false);

  /// 玻璃面层滤镜：先按参考的毛玻璃强度模糊背景，再按 [faceTransfer] 换算颜色。
  ///
  /// 模糊取 4.5，是 iOS 27 常规玻璃在工具栏尺寸上的拟合值；此前用 24，背景被糊成
  /// 一片，玻璃看上去像不透明的磨砂板。
  static final ImageFilter _lightFaceFilter = ImageFilter.compose(
    outer: _lightFaceMatrix,
    inner: ImageFilter.blur(sigmaX: 4.5, sigmaY: 4.5, tileMode: TileMode.clamp),
  );

  static final ImageFilter _darkFaceFilter = ImageFilter.compose(
    outer: _darkFaceMatrix,
    inner: ImageFilter.blur(sigmaX: 4.5, sigmaY: 4.5, tileMode: TileMode.clamp),
  );

  /// 悬浮控制层的面层滤镜；同一主题下复用同一个实例，滚动与重绘期间不再新建。
  static ImageFilter filterFor({required bool light}) =>
      light ? _lightFaceFilter : _darkFaceFilter;

  /// 背景已知且平坦时的面层颜色，省掉一次背景采样：分段控件的选中滑块盖住的
  /// 只有轨道底色，面层颜色可以直接算出来。
  static Color faceOn(Color backdrop, {required bool light}) {
    final face = faceTransfer(light: light);
    final y =
        _redLuma * backdrop.r +
        _greenLuma * backdrop.g +
        _blueLuma * backdrop.b;
    double channel(double value) =>
        (face.emission + face.transmittance * y + face.chromaGain * (value - y))
            .clamp(0.0, 1.0);
    return Color.from(
      alpha: 1,
      red: channel(backdrop.r),
      green: channel(backdrop.g),
      blue: channel(backdrop.b),
    );
  }

  static final LinearGradient _lightSurfaceGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      const Color(0xFFFFFFFF).withValues(alpha: 0.74),
      const Color(0xFFF6F7FA).withValues(alpha: 0.56),
      const Color(0xFFFFFFFF).withValues(alpha: 0.66),
    ],
    stops: const [0.0, 0.52, 1.0],
  );

  static final LinearGradient _darkSurfaceGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      const Color(0xFF2E2E35).withValues(alpha: 0.72),
      const Color(0xFF19191E).withValues(alpha: 0.80),
      const Color(0xFF24242B).withValues(alpha: 0.70),
    ],
    stops: const [0.0, 0.52, 1.0],
  );

  static final LinearGradient _lightHighlightGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      const Color(0xFFFFFFFF).withValues(alpha: 0.42),
      const Color(0xFFFFFFFF).withValues(alpha: 0.0),
    ],
    stops: const [0.0, 0.45],
  );

  static final LinearGradient _darkHighlightGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      const Color(0xFFFFFFFF).withValues(alpha: 0.11),
      const Color(0xFFFFFFFF).withValues(alpha: 0.0),
    ],
    stops: const [0.0, 0.45],
  );

  /// 液态玻璃主体垂直渐变底色。
  static LinearGradient surfaceGradient({required bool light}) =>
      light ? _lightSurfaceGradient : _darkSurfaceGradient;

  /// 顶部柔和镜面高光带，增强液态玻璃的曲面纵深感。
  static LinearGradient highlightGradient({required bool light}) =>
      light ? _lightHighlightGradient : _darkHighlightGradient;

  /// 置于深色模态遮罩之上的磨砂渐变底面（用于底部弹窗与快捷菜单卡片），保证文本对比度。
  static LinearGradient frostedGradient({
    required Color cardColor,
    required bool light,
  }) => LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: light
        ? [cardColor.withValues(alpha: 0.92), cardColor.withValues(alpha: 0.86)]
        : [
            cardColor.withValues(alpha: 0.88),
            cardColor.withValues(alpha: 0.82),
          ],
  );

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
    const pillRadius = BorderRadius.all(Radius.circular(999));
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
      ZhixinGlassRimPainter(
        borderRadius: pillRadius,
        textDirection: TextDirection.ltr,
        light: light,
        reduceTransparency: false,
        solidBorderColor: const Color(0xFFE5E5EA),
      ).paint(canvas, pillSize);
    }
    canvas.saveLayer(
      const Rect.fromLTWH(0, 0, 16, 16),
      Paint()..imageFilter = filter,
    );
    canvas.drawRSuperellipse(
      RSuperellipse.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 16, 16),
        const Radius.circular(8),
      ),
      Paint()
        ..shader = _lightSurfaceGradient.createShader(
          const Rect.fromLTWH(0, 0, 16, 16),
        ),
    );
    canvas.restore();
    // 同步预热模态遮罩模糊、超椭圆裁剪、分组发丝边框与顶栏垂直羽化渐变，减少首滚/首弹管线编译。
    const unitRect = Rect.fromLTWH(0, 0, 16, 16);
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
    canvas.drawRect(
      unitRect,
      Paint()..shader = highlightGradient(light: true).createShader(unitRect),
    );
    canvas.drawRect(
      unitRect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xE6FFFFFF), Color(0xC2FFFFFF), Color(0x00FFFFFF)],
          stops: [0.0, 0.6, 1.0],
        ).createShader(unitRect),
    );
    canvas.restore();
    canvas.drawRSuperellipse(
      unitRse,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.5
        ..color = const Color(0x73E5E5EA),
    );
    canvas.saveLayer(unitRect, Paint()..imageFilter = modalBarrierFilter);
    canvas.drawRect(unitRect, Paint()..color = const Color(0x47000000));
    canvas.restore();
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
    final light = fTheme.colors.brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final hairline = dpr > 0 ? 1.0 / dpr : 0.5;
    final radius = theme.radius.feature;
    final tileRadius = BorderRadius.circular(12);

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

    final itemContentDecoration =
        forui.FVariantsDelta<
          forui.FTappableVariantConstraint,
          forui.FTappableVariant,
          Decoration,
          forui.DecorationDelta
        >.delta([
          .base(
            forui.DecorationDelta.value(
              ShapeDecoration(
                shape: RoundedSuperellipseBorder(borderRadius: tileRadius),
                color: Colors.transparent,
              ),
            ),
          ),
          .exact({.hovered, .pressed}, .shapeDelta(color: pressedBg)),
          .exact({.focused}, .shapeDelta(color: focusedBg)),
          .exact({.disabled}, const .shapeDelta(color: Colors.transparent)),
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
        decoration: forui.DecorationDelta.value(tokens.decoration),
        backgroundFilter: tokens.reduceTransparency
            ? _noPopoverBackgroundFilter
            : _providePopoverBackgroundFilter,
        sectionStyle: .delta(
          dividerColor: forui.FVariants.all(tokens.dividerColor),
          dividerWidth: tokens.hairline,
          itemStyle: .delta(
            backgroundColor: forui.FVariants.all(Colors.transparent),
            contentDecoration: tokens.itemContentDecoration,
          ),
        ),
      ),
    );
  }
}

/// 悬浮液态玻璃容器：负责纯净外投影、背景毛玻璃采样与面层换算、切面高光与暗色
/// 轮廓；系统减少透明度或高对比度时自动退回实色卡片。
class ZhixinLiquidGlass extends StatelessWidget {
  const ZhixinLiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(999)),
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
    final light =
        forui.FTheme.of(context).colors.brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;
    final direction = Directionality.of(context);

    final interior = Stack(
      children: [
        child,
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
              ),
            ),
          ),
        ),
      ],
    );

    return CustomPaint(
      painter: ZhixinGlassShadowPainter(
        borderRadius: borderRadius,
        textDirection: direction,
        light: light,
        reduceTransparency: reduceTransparency,
        subtle: subtleShadow,
      ),
      child: ClipRSuperellipse(
        borderRadius: borderRadius,
        child: reduceTransparency
            ? DecoratedBox(
                decoration: BoxDecoration(color: theme.colors.card),
                child: interior,
              )
            : ZhixinGlass.backdropFilter(
                context,
                filter: ZhixinGlass.filterFor(light: light),
                child: interior,
              ),
      ),
    );
  }
}

/// 悬浮玻璃的切面：顶壁与底壁的折射高光、两侧渐隐的暗色轮廓，以及顶壁投在面上的
/// 微弱内阴影。
///
/// 参数按 iOS 27 常规玻璃的公开拟合：高光 [glintWidth] 宽，只在朝向光的上下两壁
/// 成一条亮线，绕到侧面渐隐；轮廓 [contourWidth] 宽，压在光顺不上的地方，深色下
/// 最强，正是深色玻璃轮廓那一圈暗边；内阴影从顶壁向内约 16 落底，向下偏移 6，只
/// 吸收透射进来的那部分光，不改变玻璃自身的自发光。系统减少透明度或给了
/// [borderColorOverride] 时退回一圈实色描边。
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
  });

  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final bool light;
  final bool reduceTransparency;
  final Color solidBorderColor;
  final Color? borderColorOverride;
  final double strokeWidth;

  /// 高光与轮廓的整体强度；拖动浮起时略微增强。
  final double strength;

  /// 高光线的宽度；与 [ZhixinGlass] 的公开拟合一致。
  static const double glintWidth = 1.2;

  /// 暗色轮廓的宽度。
  static const double contourWidth = 0.75;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final resolved = borderRadius.resolve(textDirection);

    if (reduceTransparency || borderColorOverride != null) {
      final rse = resolved.toRSuperellipse(rect.deflate(strokeWidth / 2));
      canvas.drawRSuperellipse(
        rse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..color = borderColorOverride ?? solidBorderColor,
      );
      return;
    }

    final contourRse = resolved.toRSuperellipse(rect.deflate(contourWidth / 2));
    canvas.drawRSuperellipse(
      contourRse,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = contourWidth
        ..shader = _contourGradient().createShader(rect),
    );

    final glintRse = resolved.toRSuperellipse(rect.deflate(glintWidth / 2));
    canvas.drawRSuperellipse(
      glintRse,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = glintWidth
        ..shader = _glintGradient().createShader(rect),
    );

    // 顶壁投在面上的内阴影：只有朝向光的一侧有，底壁没有。
    final shortSide = size.shortestSide;
    final depth = math.min(16.0, shortSide * 0.32);
    final offset = math.min(6.0, shortSide * 0.12);
    if (depth <= 0.5) return;
    final band = Rect.fromLTWH(0, 0, size.width, offset + depth);
    canvas.save();
    canvas.clipRSuperellipse(glintRse);
    canvas.drawRect(
      band,
      Paint()
        ..shader = _bevelGradient(
          offset: offset,
          depth: depth,
        ).createShader(band),
    );
    canvas.restore();
  }

  /// 上下两壁的亮线：顶壁最强，越过两侧渐隐，底壁留一道较弱的回光。
  LinearGradient _glintGradient() {
    final top = (light ? 0.98 : 0.92) * strength;
    final bottom = (light ? 0.62 : 0.58) * strength;
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        const Color(0xFFFFFFFF).withValues(alpha: top.clamp(0.0, 1.0)),
        const Color(0xFFFFFFFF).withValues(alpha: 0),
        const Color(0xFFFFFFFF).withValues(alpha: 0),
        const Color(0xFFFFFFFF).withValues(alpha: bottom.clamp(0.0, 1.0)),
      ],
      stops: const [0.0, 0.26, 0.74, 1.0],
    );
  }

  /// 压在高光消失处的暗色轮廓：两侧最重，顶壁与底壁让给高光。
  LinearGradient _contourGradient() {
    final side = (light ? 0.22 : 0.46) * strength;
    final end = (light ? 0.03 : 0.02) * strength;
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        const Color(0xFF000000).withValues(alpha: end.clamp(0.0, 1.0)),
        const Color(0xFF000000).withValues(alpha: side.clamp(0.0, 1.0)),
        const Color(0xFF000000).withValues(alpha: side.clamp(0.0, 1.0)),
        const Color(0xFF000000).withValues(alpha: end.clamp(0.0, 1.0)),
      ],
      stops: const [0.0, 0.26, 0.74, 1.0],
    );
  }

  /// 顶壁压在面上的内阴影：偏移处最深，向内渐淡到零。
  LinearGradient _bevelGradient({
    required double offset,
    required double depth,
  }) {
    final peak = (light ? 0.06 : 0.14) * strength;
    final total = offset + depth;
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        const Color(0xFF000000).withValues(alpha: 0),
        const Color(0xFF000000).withValues(alpha: peak.clamp(0.0, 1.0)),
        const Color(0xFF000000).withValues(alpha: 0),
      ],
      stops: [0.0, (offset / total).clamp(0.0, 0.9), 1.0],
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
      oldDelegate.strength != strength;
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

/// 外层液态玻璃切面描边：左上与顶部呈清亮折射高光，底部有柔和回弹反光。
class ZhixinGlassRimPainter extends CustomPainter {
  const ZhixinGlassRimPainter({
    required this.borderRadius,
    required this.textDirection,
    required this.light,
    required this.reduceTransparency,
    required this.solidBorderColor,
    this.borderColorOverride,
    this.strokeWidth = 1.0,
  });

  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final bool light;
  final bool reduceTransparency;
  final Color solidBorderColor;
  final Color? borderColorOverride;
  final double strokeWidth;

  static const int _maxCacheEntries = 64;
  static final LinkedHashMap<
    (Size, BorderRadius, TextDirection, bool, bool, Color, Color?, double),
    ({RSuperellipse rse, Paint paint})
  >
  _cache = LinkedHashMap();

  static final LinearGradient _lightRimGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [
      const Color(0xFFFFFFFF).withValues(alpha: 0.94),
      const Color(0xFF000000).withValues(alpha: 0.07),
      const Color(0xFFFFFFFF).withValues(alpha: 0.65),
    ],
    stops: const [0.0, 0.52, 1.0],
  );

  static final LinearGradient _darkRimGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [
      const Color(0xFFFFFFFF).withValues(alpha: 0.30),
      const Color(0xFFFFFFFF).withValues(alpha: 0.06),
      const Color(0xFFFFFFFF).withValues(alpha: 0.16),
    ],
    stops: const [0.0, 0.52, 1.0],
  );

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final key = (
      size,
      borderRadius,
      textDirection,
      light,
      reduceTransparency,
      solidBorderColor,
      borderColorOverride,
      strokeWidth,
    );
    var entry = _cache.remove(key);
    if (entry == null) {
      final rect = (Offset.zero & size).deflate(strokeWidth / 2);
      final rse = borderRadius.resolve(textDirection).toRSuperellipse(rect);
      final Paint paint;
      if (reduceTransparency || borderColorOverride != null) {
        paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..color = borderColorOverride ?? solidBorderColor;
      } else {
        final gradient = light ? _lightRimGradient : _darkRimGradient;
        paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..shader = gradient.createShader(rect);
      }
      entry = (rse: rse, paint: paint);
      if (_cache.length >= _maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
    }
    _cache[key] = entry;
    canvas.drawRSuperellipse(entry.rse, entry.paint);
  }

  @override
  bool shouldRepaint(covariant ZhixinGlassRimPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.light != light ||
      oldDelegate.reduceTransparency != reduceTransparency ||
      oldDelegate.solidBorderColor != solidBorderColor ||
      oldDelegate.borderColorOverride != borderColorOverride ||
      oldDelegate.strokeWidth != strokeWidth;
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
  });

  final Color cardColor;
  final Color solidBorderColor;
  final bool light;
  final bool reduceTransparency;
  final BorderRadius borderRadius;
  final bool subtleShadow;
  final bool frosted;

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
          frosted == other.frosted);

  @override
  int get hashCode => Object.hash(
    cardColor,
    solidBorderColor,
    light,
    reduceTransparency,
    borderRadius,
    subtleShadow,
    frosted,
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

    canvas.save();
    canvas.clipRSuperellipse(rse);
    if (decoration.reduceTransparency) {
      canvas.drawRect(rect, Paint()..color = decoration.cardColor);
    } else {
      final surface = decoration.frosted
          ? ZhixinGlass.frostedGradient(
              cardColor: decoration.cardColor,
              light: decoration.light,
            )
          : ZhixinGlass.surfaceGradient(light: decoration.light);
      canvas.drawRect(rect, Paint()..shader = surface.createShader(rect));
      canvas.drawRect(
        rect,
        Paint()
          ..shader = ZhixinGlass.highlightGradient(light: decoration.light)
              .createShader(rect),
      );
    }
    canvas.restore();

    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    ZhixinGlassRimPainter(
      borderRadius: decoration.borderRadius,
      textDirection: direction,
      light: decoration.light,
      reduceTransparency: decoration.reduceTransparency,
      solidBorderColor: decoration.solidBorderColor,
    ).paint(canvas, size);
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
         duration: const Duration(milliseconds: 180),
         reverseDuration: const Duration(milliseconds: 220),
         value: 0.0,
       ),
       _lastHapticSlot = initialIndex;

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
  double? _animatingTarget;
  bool _disposed = false;

  Animation<double> get position => _position;
  Animation<double> get lift => _lift;
  double get stretch => _stretch;
  bool get dragging => _dragging;

  void syncIndex(int newIndex, int oldIndex) {
    final maxSlot = math.max(0, countProvider() - 1).toDouble();
    if (!_dragging && newIndex != oldIndex) {
      final target = newIndex.toDouble();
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
    _animateToSlot(indexProvider().toDouble());
  }

  void handleTap(int index) {
    final current = indexProvider();
    if (index != current) {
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
        _animateToSlot(actual.toDouble());
      }
    });
  }

  void dispose() {
    _disposed = true;
    _position.dispose();
    _lift.dispose();
  }
}

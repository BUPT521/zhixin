part of 'zhixin_glass.dart';

/// 分段控件的选中胶囊。浮起时，文字下的纯色背景淡出，文字上的透镜等比放大。
/// 透镜不采样背景，也不做边缘折射。
class ZhixinGlassLens {
  const ZhixinGlassLens._();

  static const ({double x, double y}) segmentGrow =
      ZhixinGlassTokens.segmentGrow;

  static const double segmentMagnification =
      ZhixinGlassTokens.segmentMagnification;

  /// 透镜内部的光：完全浮起时光心的加色强度。苹果的可交互玻璃按下时“从内部
  /// 亮起”，透镜是手指正下方那块玻璃。浅色下再亮就把透镜下面的主题色图标冲成
  /// 一片白，两种外观都收在 0.08。
  static double lensGlowFor({required bool light}) =>
      ZhixinGlassTokens.lensGlow;

  /// 透镜切面在完全浮起时的强度：比玻璃底座的切面亮一档，透镜要比底座更像一块
  /// 独立的厚玻璃。
  static const double lensChromeStrength = ZhixinGlassTokens.lensChromeStrength;

  /// 按浮起进度与拖动拉伸算出胶囊的横纵缩放。
  ///
  /// 拉伸只在浮起时生效。
  static ({double x, double y}) scale({
    required double lift,
    required double stretch,
    required ({double x, double y}) grow,
  }) {
    final progress = lift.clamp(0.0, 1.0);
    final stretchAmount = stretch.abs() * ZhixinGlassTokens.stretchX * progress;
    return (
      x: 1.0 + grow.x * lift + stretchAmount,
      y: 1.0 + grow.y * lift - stretchAmount * ZhixinGlassTokens.stretchYRatio,
    );
  }

  /// 透镜在轨道坐标里的矩形：与 [ZhixinSlotCapsule] 同一套位移与缩放。
  static Rect rect({
    required ZhixinSlotSliderController slider,
    required double trackWidth,
    required double trackHeight,
    required int count,
    required ({double x, double y}) grow,
    required bool rtl,
  }) {
    final slotWidth = count > 0 ? trackWidth / count : trackWidth;
    final logicalX = slider.position.value * slotWidth;
    final dx = rtl ? (trackWidth - slotWidth - logicalX) : logicalX;
    final s = scale(
      lift: slider.lift.value,
      stretch: slider.stretch,
      grow: grow,
    );
    final center = Offset(dx + slotWidth / 2, trackHeight / 2);
    return Rect.fromCenter(
      center: center,
      width: slotWidth * s.x,
      height: trackHeight * s.y,
    );
  }

  /// 压在实色轨道上的平底颜色（分段控件）。
  static Color platterOnTrack(ZhixinTheme theme) =>
      theme.colors.surfaceSelected;

  /// 透镜面层的色纱：几乎透明，浅色下给一点白，深色下更少，透过去的图标与文字只
  /// 轻微变淡。
  static Color lensTint({required bool light}) => const Color(0xFFFFFFFF)
      .withValues(
        alpha: light
            ? ZhixinGlassTokens.lensTintLight
            : ZhixinGlassTokens.lensTintDark,
      );
}

/// 把选中胶囊的一层（平底或透镜）放到滑块当前的位置与缩放上。
///
/// 平底与透镜各包一层，读同一个 [ZhixinSlotSliderController]，所以两层总是叠在
/// 一起移动；子树只建一次，每帧只换位移与缩放两个变换。
class ZhixinSlotCapsule extends StatelessWidget {
  const ZhixinSlotCapsule({
    super.key,
    required this.slider,
    required this.trackWidth,
    required this.count,
    this.grow,
    required this.child,
  });

  final ZhixinSlotSliderController slider;
  final double trackWidth;
  final int count;
  final ({double x, double y})? grow;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final slotWidth = count > 0 ? trackWidth / count : trackWidth;
    return Align(
      alignment: Alignment.centerLeft,
      child: AnimatedBuilder(
        animation: slider.listenable,
        child: SizedBox(
          width: slotWidth,
          height: double.infinity,
          child: child,
        ),
        builder: (context, child) {
          final logicalX = slider.position.value * slotWidth;
          final dx = isRtl ? (trackWidth - slotWidth - logicalX) : logicalX;
          final expansion = grow;
          if (expansion == null) {
            return Transform.translate(offset: Offset(dx, 0), child: child);
          }
          final s = ZhixinGlassLens.scale(
            lift: slider.lift.value,
            stretch: slider.stretch,
            grow: expansion,
          );
          return Transform(
            alignment: Alignment.center,
            transform: Matrix4.diagonal3Values(s.x, s.y, 1.0)
              ..setTranslationRaw(dx, 0.0, 0.0),
            child: child,
          );
        },
      ),
    );
  }
}

/// 选中胶囊的平底：一块纯色，随浮起淡出。
class ZhixinLensPlatterPainter extends CustomPainter {
  ZhixinLensPlatterPainter({
    required this.lift,
    required this.color,
    required this.borderRadius,
    required this.textDirection,
  }) : super(repaint: lift);

  final Animation<double> lift;
  final Color color;
  final BorderRadius borderRadius;
  final TextDirection textDirection;

  Size? _lastSize;
  BorderRadius? _lastBorderRadius;
  TextDirection? _lastTextDirection;
  RSuperellipse? _silhouette;
  final Paint _paint = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final visible = 1.0 - lift.value.clamp(0.0, 1.0);
    if (visible <= 0.002) return;
    var silhouette = _silhouette;
    if (silhouette == null ||
        _lastSize != size ||
        _lastBorderRadius != borderRadius ||
        _lastTextDirection != textDirection) {
      _lastSize = size;
      _lastBorderRadius = borderRadius;
      _lastTextDirection = textDirection;
      silhouette = borderRadius
          .resolve(textDirection)
          .toRSuperellipse(Offset.zero & size);
      _silhouette = silhouette;
    }
    _paint.color = color.withValues(alpha: color.a * visible);
    canvas.drawRSuperellipse(silhouette, _paint);
  }

  @override
  bool shouldRepaint(covariant ZhixinLensPlatterPainter oldDelegate) =>
      oldDelegate.lift != lift ||
      oldDelegate.color != color ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection;
}

/// 选中胶囊的透镜：外投影、几乎透明的面、切面高光与暗色轮廓，随浮起显现。
///
/// 画在图标与文字之上，所以面不能是实色；投影挖空胶囊内部，只落在外面，不压暗
/// 透镜下面的图标。切面强度按百分位取整复用同一个画笔，浮起过程里不逐帧新建
/// 画笔与着色器实例。
class ZhixinLensPainter extends CustomPainter {
  ZhixinLensPainter({
    required this.lift,
    required this.light,
    required this.borderRadius,
    required this.textDirection,
    required this.pixelRatio,
    required this.solidBorderColor,
  }) : super(repaint: lift);

  final Animation<double> lift;
  final bool light;
  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final double pixelRatio;
  final Color solidBorderColor;

  ZhixinGlassChromePainter? _chrome;
  int _step = -1;

  (Size, BorderRadius, TextDirection, bool)? _geometryKey;
  _LensGeometry? _geometry;
  final Paint _tintPaint = Paint();
  final Paint _glowPaint = Paint()..blendMode = BlendMode.plus;
  double _lastGlow = -1;

  _LensGeometry _geometryFor(Size size) {
    final key = (size, borderRadius, textDirection, light);
    final cached = _geometry;
    if (cached != null && _geometryKey == key) return cached;

    final rect = Offset.zero & size;
    final silhouette = borderRadius
        .resolve(textDirection)
        .toRSuperellipse(rect);
    final shadows = ZhixinGlass.outerShadows(
      light: light,
      reduceTransparency: false,
      subtle: true,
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
      ..addRSuperellipse(silhouette);
    final shadowLayers = [
      for (final shadow in shadows)
        (
          rse: silhouette.shift(shadow.offset),
          paint: shadow.toPaint(),
          baseColor: shadow.color,
        ),
    ];
    final glowShader =
        RadialGradient(
          colors: [
            const Color(0xFFFFFFFF),
            const Color(0xFFFFFFFF)
                .withValues(alpha: ZhixinGlassTokens.lensGlowSecondary),
            const Color(0x00FFFFFF),
          ],
          stops: const [0.0, 0.5, 1.0],
        ).createShader(
          Rect.fromCircle(
            center: rect.center,
            radius: size.longestSide * ZhixinGlassTokens.lensGlowRadius,
          ),
        );
    final geometry = _LensGeometry(
      rect: rect,
      silhouette: silhouette,
      clipPath: clipPath,
      shadowLayers: shadowLayers,
      baseTint: ZhixinGlassLens.lensTint(light: light),
      glowShader: glowShader,
    );
    _geometryKey = key;
    _geometry = geometry;
    _glowPaint.shader = glowShader;
    _lastGlow = -1;
    _chrome = null;
    _step = -1;
    return geometry;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final progress = lift.value.clamp(0.0, 1.0);
    if (progress <= 0.01) return;
    final geometry = _geometryFor(size);
    final rect = geometry.rect;
    final silhouette = geometry.silhouette;

    // 外投影：挖空内部，只在透镜外面落一圈，深浅随浮起渐显。
    // 透镜只比底座高一点，使用轻量投影。
    canvas.save();
    canvas.clipPath(geometry.clipPath);
    for (final layer in geometry.shadowLayers) {
      layer.paint.color = layer.baseColor.withValues(
        alpha: layer.baseColor.a * progress,
      );
      canvas.drawRSuperellipse(layer.rse, layer.paint);
    }
    canvas.restore();

    // 面：一层很淡的色纱，图标与文字从下面透上来。
    final tint = geometry.baseTint;
    _tintPaint.color = tint.withValues(alpha: tint.a * progress);
    canvas.drawRSuperellipse(silhouette, _tintPaint);

    // 光：透镜从内部亮起，光心在透镜中间，随浮起显现。
    final glow = (ZhixinGlassLens.lensGlowFor(light: light) * progress).clamp(
      0.0,
      1.0,
    );
    if (glow > 0.002) {
      if (glow != _lastGlow) {
        _lastGlow = glow;
        _glowPaint.colorFilter = ColorFilter.mode(
          Color.from(alpha: glow, red: 1, green: 1, blue: 1),
          BlendMode.dstIn,
        );
      }
      canvas.save();
      canvas.clipRSuperellipse(silhouette);
      canvas.drawRect(rect, _glowPaint);
      canvas.restore();
    }

    // 切面：高光与暗色轮廓随浮起从无到有。
    final step =
        (progress *
                ZhixinGlassLens.lensChromeStrength *
                ZhixinGlassTokens.lensChromeSteps)
            .round();
    if (step <= 0) return;
    if (step != _step || _chrome == null) {
      _step = step;
      _chrome = ZhixinGlassChromePainter(
        borderRadius: borderRadius,
        textDirection: textDirection,
        light: light,
        reduceTransparency: false,
        solidBorderColor: solidBorderColor,
        strength: step / 100,
        pixelRatio: pixelRatio,
      );
    }
    _chrome!.paint(canvas, size);
  }

  @override
  bool shouldRepaint(covariant ZhixinLensPainter oldDelegate) =>
      oldDelegate.lift != lift ||
      oldDelegate.light != light ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.pixelRatio != pixelRatio ||
      oldDelegate.solidBorderColor != solidBorderColor;
}

class _LensGeometry {
  const _LensGeometry({
    required this.rect,
    required this.silhouette,
    required this.clipPath,
    required this.shadowLayers,
    required this.baseTint,
    required this.glowShader,
  });

  final Rect rect;
  final RSuperellipse silhouette;
  final Path clipPath;
  final List<({RSuperellipse rse, Paint paint, Color baseColor})> shadowLayers;
  final Color baseTint;
  final Shader glowShader;
}

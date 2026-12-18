part of 'zhixin_glass.dart';

// 选中胶囊的两层外观：静息时的平底与按住、拖动、行进时的透明透镜。

/// 选中胶囊的外观令牌，底栏、侧栏与分段控件共用。
///
/// 按 iOS 26 的做法拆成两层，随浮起进度 `lift` 交叉过渡：
///
/// - 平底：画在图标与文字下面，一块不带投影、不带切面的纯色底，静息时只有它。
///   底栏与侧栏压在玻璃上，取正文色的一成上下；分段控件压在轨道上，取
///   [ZhixinColors.surfaceSelected]。
/// - 透镜：画在图标与文字上面，面几乎透明，只有切面高光、暗色轮廓与外投影，
///   按住与拖动时透过它看得见下面的图标与文字。尺寸比槽位大一圈，底栏上会越出
///   玻璃底座的上下缘。
///
/// 两层在同一个变换里移动与缩放，透镜浮起时平底同步淡出，落回时反过来。透镜里
/// 另有一层背景放大（[ZhixinLensMagnifier]）：透过透镜看到的图标与文字被放大，
/// 放大倍数随浮起进度从 1 升上去，透镜是“聚光成形”地出现，而不是淡入，见
/// ADR-0140。边缘的折射仍没有做。
class ZhixinGlassLens {
  const ZhixinGlassLens._();

  /// 底栏透镜相对槽位的放大量：宽多一成二，高多三成，越出底栏上下缘各 4 左右。
  static const ({double x, double y}) barGrow = (x: 0.12, y: 0.30);

  /// 分段控件透镜的放大量：轨道只有 44 高，高多两成半，越出轨道上下缘各 1 到 2。
  static const ({double x, double y}) segmentGrow = (x: 0.10, y: 0.25);

  /// 拖动速度带来的横向拉伸上限与纵向补偿比例。
  static const double _stretchX = 0.06;
  static const double _stretchYRatio = 0.45;

  /// 透镜完全浮起时对下面内容的放大倍数。底栏的图标与文字小，放大一成二才看得出
  /// 是透过一块透镜在看；分段控件的页签字更大、轨道更窄，放大到 1.08 就够，再大
  /// 字会顶到透镜边上。
  static const double barMagnification = 1.12;
  static const double segmentMagnification = 1.08;

  /// 透镜内部的光：完全浮起时光心的加色强度。苹果的可交互玻璃按下时“从内部
  /// 亮起”，透镜是手指正下方那块玻璃。浅色下再亮就把透镜下面的主题色图标冲成
  /// 一片白，两种外观都收在 0.08。
  static double lensGlowFor({required bool light}) => 0.08;

  /// 透镜切面在完全浮起时的强度：比玻璃底座的切面亮一档，透镜要比底座更像一块
  /// 独立的厚玻璃。
  static const double lensChromeStrength = 1.3;

  /// 按浮起进度与拖动拉伸算出胶囊的横纵缩放。
  ///
  /// [lift] 取原值：弹簧过冲时会略大于 1 或略小于 0，透镜因此放大过头一点再回来，
  /// 落回时略缩一点再落定。拉伸只在浮起时生效。
  static ({double x, double y}) scale({
    required double lift,
    required double stretch,
    required ({double x, double y}) grow,
  }) {
    final progress = lift.clamp(0.0, 1.0);
    final stretchAmount = stretch.abs() * _stretchX * progress;
    return (
      x: 1.0 + grow.x * lift + stretchAmount,
      y: 1.0 + grow.y * lift - stretchAmount * _stretchYRatio,
    );
  }

  /// 压在玻璃底座上的平底颜色（底栏与侧栏）：正文色叠一成上下，浅色下是一块浅灰，
  /// 深色下是一块亮灰，换主题色时不变。
  static Color platterOnGlass(ZhixinTheme theme, {required bool light}) =>
      theme.colors.onSurface.withValues(alpha: light ? 0.07 : 0.13);

  /// 压在实色轨道上的平底颜色（分段控件）。
  static Color platterOnTrack(ZhixinTheme theme) =>
      theme.colors.surfaceSelected;

  /// 透镜面层的色纱：几乎透明，浅色下给一点白，深色下更少，透过去的图标与文字只
  /// 轻微变淡。
  static Color lensTint({required bool light}) =>
      const Color(0xFFFFFFFF).withValues(alpha: light ? 0.10 : 0.05);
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
    required this.grow,
    required this.child,
  });

  final ZhixinSlotSliderController slider;
  final double trackWidth;
  final int count;
  final ({double x, double y}) grow;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final slotWidth = count > 0 ? trackWidth / count : trackWidth;
    return Align(
      alignment: Alignment.centerLeft,
      child: AnimatedBuilder(
        animation: Listenable.merge([slider.position, slider.lift]),
        child: SizedBox(
          width: slotWidth,
          height: double.infinity,
          child: child,
        ),
        builder: (context, child) {
          final logicalX = slider.position.value * slotWidth;
          final dx = isRtl ? (trackWidth - slotWidth - logicalX) : logicalX;
          final s = ZhixinGlassLens.scale(
            lift: slider.lift.value,
            stretch: slider.stretch,
            grow: grow,
          );
          return Transform.translate(
            offset: Offset(dx, 0),
            child: Transform.scale(scaleX: s.x, scaleY: s.y, child: child),
          );
        },
      ),
    );
  }
}

/// 选中胶囊的透镜放大层：透过透镜看到的内容按浮起进度放大。
///
/// 放在透镜画笔前面的一层：背景采样只看得见它之前画的东西（底座、平底、图标与
/// 文字），看不见透镜自己的色纱与切面。只在浮起时存在，静息时整层拿掉，不付
/// 背景采样的成本；浮起期间每帧只换一个矩阵滤镜。
///
/// 位置与尺寸用 [Positioned] 算好直接摆，不套 [Transform]：矩阵滤镜按所在图层的
/// 本地坐标解释，外面套一层缩放时不同后端的结果不一致，摆在只有平移的图层里与
/// Flutter 自带的放大镜同一种用法。不用 [BackdropGroup] 共享采样：共享的那份
/// 背景是在底座之前拍的，里面没有图标。
class ZhixinLensMagnifier extends StatelessWidget {
  const ZhixinLensMagnifier({
    super.key,
    required this.slider,
    required this.trackWidth,
    required this.count,
    required this.grow,
    required this.magnification,
    required this.borderRadius,
  });

  final ZhixinSlotSliderController slider;
  final double trackWidth;
  final int count;
  final ({double x, double y}) grow;
  final double magnification;
  final BorderRadius borderRadius;

  /// 透镜在轨道坐标里的矩形：与 [ZhixinSlotCapsule] 同一套位移与缩放。
  static Rect lensRect({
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
    final s = ZhixinGlassLens.scale(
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

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return LayoutBuilder(
      builder: (context, constraints) => AnimatedBuilder(
        animation: Listenable.merge([slider.position, slider.lift]),
        builder: (context, _) {
          final progress = slider.liftProgress;
          if (progress <= 0.01) return const SizedBox.shrink();
          final rect = lensRect(
            slider: slider,
            trackWidth: trackWidth,
            trackHeight: constraints.maxHeight,
            count: count,
            grow: grow,
            rtl: rtl,
          );
          if (rect.isEmpty) return const SizedBox.shrink();
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fromRect(
                rect: rect,
                child: ClipRSuperellipse(
                  borderRadius: borderRadius,
                  child: _LensMagnification(
                    scale: 1 + (magnification - 1) * progress,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _LensMagnification extends SingleChildRenderObjectWidget {
  const _LensMagnification({required this.scale, super.child});

  final double scale;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLensMagnification(scale);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLensMagnification renderObject,
  ) {
    renderObject.scale = scale;
  }
}

/// 以自身中心为焦点放大背景，做法与 Flutter 的 `RawMagnifier` 相同。
class _RenderLensMagnification extends RenderProxyBox {
  _RenderLensMagnification(this._scale);

  double _scale;
  double get scale => _scale;
  set scale(double value) {
    if (_scale == value) return;
    _scale = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  BackdropFilterLayer? get layer => super.layer as BackdropFilterLayer?;

  @override
  void paint(PaintingContext context, Offset offset) {
    final center = Alignment.center.alongSize(size) + offset;
    final matrix = Matrix4.identity()
      ..translateByDouble(
        center.dx * (1 - _scale),
        center.dy * (1 - _scale),
        0,
        1,
      )
      ..scaleByDouble(_scale, _scale, _scale, 1);
    final filter = ImageFilter.matrix(
      matrix.storage,
      filterQuality: FilterQuality.medium,
    );
    if (layer == null) {
      layer = BackdropFilterLayer(filter: filter);
    } else {
      layer!.filter = filter;
    }
    context.pushLayer(layer!, super.paint, offset);
  }
}

/// 选中胶囊的平底：一块纯色，随浮起淡出。
class ZhixinLensPlatterPainter extends CustomPainter {
  ZhixinLensPlatterPainter({
    required this.lift,
    required this.color,
    required this.borderRadius,
    required this.textDirection,
    this.edgeColor,
  }) : super(repaint: lift);

  final Animation<double> lift;
  final Color color;
  final BorderRadius borderRadius;
  final TextDirection textDirection;

  /// 可选的发丝边，用在与底色只差一档的轨道上（浅色分段控件），平底不靠投影也
  /// 看得出边。
  final Color? edgeColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final visible = 1.0 - lift.value.clamp(0.0, 1.0);
    if (visible <= 0.002) return;
    final silhouette = borderRadius
        .resolve(textDirection)
        .toRSuperellipse(Offset.zero & size);
    canvas.drawRSuperellipse(
      silhouette,
      Paint()..color = color.withValues(alpha: color.a * visible),
    );
    final edge = edgeColor;
    if (edge != null) {
      canvas.drawRSuperellipse(
        borderRadius
            .resolve(textDirection)
            .toRSuperellipse((Offset.zero & size).deflate(0.25)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5
          ..color = edge.withValues(alpha: edge.a * visible),
      );
    }
  }

  @override
  bool shouldRepaint(covariant ZhixinLensPlatterPainter oldDelegate) =>
      oldDelegate.lift != lift ||
      oldDelegate.color != color ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.edgeColor != edgeColor;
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

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final progress = lift.value.clamp(0.0, 1.0);
    if (progress <= 0.01) return;
    final rect = Offset.zero & size;
    final silhouette = borderRadius
        .resolve(textDirection)
        .toRSuperellipse(rect);

    // 外投影：挖空内部，只在透镜外面落一圈，深浅随浮起渐显。
    // 取轻量那一组：透镜只比底座高一点，投影重了像一块浮在底栏外的实体卡片。
    final shadows = ZhixinGlass.outerShadows(
      light: light,
      reduceTransparency: false,
      subtle: true,
    );
    canvas.save();
    canvas.clipPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rect.inflate(80))
        ..addRSuperellipse(silhouette),
    );
    for (final shadow in shadows) {
      canvas.drawRSuperellipse(
        silhouette.shift(shadow.offset),
        shadow
            .copyWith(
              color: shadow.color.withValues(alpha: shadow.color.a * progress),
            )
            .toPaint(),
      );
    }
    canvas.restore();

    // 面：一层很淡的色纱，图标与文字从下面透上来。
    final tint = ZhixinGlassLens.lensTint(light: light);
    canvas.drawRSuperellipse(
      silhouette,
      Paint()..color = tint.withValues(alpha: tint.a * progress),
    );

    // 光：透镜从内部亮起，光心在透镜中间，随浮起显现。
    final glow = ZhixinGlassLens.lensGlowFor(light: light) * progress;
    if (glow > 0.002) {
      final white = const Color(0xFFFFFFFF);
      canvas.save();
      canvas.clipRSuperellipse(silhouette);
      canvas.drawRect(
        rect,
        Paint()
          ..blendMode = BlendMode.plus
          ..shader =
              RadialGradient(
                colors: [
                  white.withValues(alpha: glow),
                  white.withValues(alpha: glow * 0.4),
                  white.withValues(alpha: 0),
                ],
                stops: const [0.0, 0.5, 1.0],
              ).createShader(
                Rect.fromCircle(
                  center: rect.center,
                  radius: size.longestSide * 0.6,
                ),
              ),
      );
      canvas.restore();
    }

    // 切面：高光与暗色轮廓随浮起从无到有。
    final step = (progress * ZhixinGlassLens.lensChromeStrength * 100).round();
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

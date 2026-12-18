part of 'zhixin_glass.dart';

// 选中胶囊的两层外观：静息时的平底与按住、拖动、行进时的透明透镜。

/// 选中胶囊的外观令牌，底栏、侧栏与分段控件共用。
///
/// 按 iOS 26 的做法拆成两层，随浮起进度 `lift` 交叉过渡：
///
/// - 平底：画在图标与文字下面，一块不带投影、不带切面的纯色底，静息时只有它。
///   底栏与侧栏压在玻璃上，取正文色的一成上下；分段控件压在轨道上，取
///   [ZhixinColors.surfaceSelected]。静息时它比槽位收一圈，四周露出底座的边。
/// - 透镜：画在图标与文字上面，面几乎透明，只有切面高光、暗色轮廓与外投影，
///   按住与拖动时透过它看得见下面的图标与文字。尺寸比槽位大一圈，底栏上会越出
///   玻璃底座的上下缘。
///
/// 两层在同一个变换里移动与缩放，透镜浮起时平底同步淡出，落回时反过来。真机的
/// 透镜还会把下面的内容放大、在边缘折射，这里没有背景采样，只做明暗，见 ADR。
class ZhixinGlassLens {
  const ZhixinGlassLens._();

  /// 底栏与侧栏静息时相对槽位收进的比例：宽收 8%、高收 14%。平底不贴满整个槽位，
  /// 四周留出一圈空隙，选中项才像一颗放在底座里的胶囊而不是一块填满的板。
  static const ({double x, double y}) barRest = (x: 0.08, y: 0.14);

  /// 底栏透镜相对槽位的放大量：宽多一成六，高多三成八，越出底栏上下缘各 6 左右。
  static const ({double x, double y}) barGrow = (x: 0.16, y: 0.38);

  /// 分段控件静息时相对槽位收进的比例：宽收 6%、高收 14%，比底栏略窄一档，
  /// 因为在 48 高的实色轨道里再收一道就能看清选中的是哪一格。
  static const ({double x, double y}) segmentRest = (x: 0.06, y: 0.14);

  /// 分段控件透镜的放大量：轨道只有 48 高，高多三成，越出轨道上下缘各 3 左右。
  static const ({double x, double y}) segmentGrow = (x: 0.12, y: 0.30);

  /// 拖动速度带来的横向拉伸上限与纵向补偿比例。
  static const double _stretchX = 0.06;
  static const double _stretchYRatio = 0.45;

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
    required ({double x, double y}) rest,
  }) {
    final progress = lift.clamp(0.0, 1.0);
    final stretchAmount = stretch.abs() * _stretchX * progress;
    // 静息时从 1 - rest 起步，浮起时走到 1 + grow；弹簧过冲会在两端再多走一点。
    final x = 1.0 - rest.x + (grow.x + rest.x) * lift + stretchAmount;
    final y =
        1.0 -
        rest.y +
        (grow.y + rest.y) * lift -
        stretchAmount * _stretchYRatio;
    return (x: x, y: y);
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
    required this.rest,
    required this.child,
  });

  final ZhixinSlotSliderController slider;
  final double trackWidth;
  final int count;
  final ({double x, double y}) grow;
  final ({double x, double y}) rest;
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
            rest: rest,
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

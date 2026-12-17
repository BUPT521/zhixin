part of 'workspace_widgets.dart';

// 品牌幼苗标记与其绘制。

/// 品牌标记：启动页上的那株幼苗，默认颜色与原生启动图一致。
///
/// 图形取自启动页的 `android/.../ic_splash_sprout.xml`（108 见方的视口），与桌面
/// 图标的 `ic_launcher_foreground.xml` 同形：叶片与茎用一色，土块取它的三成半透明。
/// 不传 [ink] 时取品牌蓝，接得上手机上的启动图；用在跟随主题色的位置时（首页没有
/// 启用人格时的头像）由调用方传入主题里的颜色。
class ZhixinMark extends StatelessWidget {
  const ZhixinMark({super.key, this.size = 36, this.ink});

  /// 幼苗的高度；宽度按图形比例约为它的 0.72。
  final double size;

  /// 叶片与茎的颜色，土块取它的三成半透明；为空时取品牌蓝。
  final Color? ink;

  @override
  Widget build(BuildContext context) {
    final brightness = forui.FTheme.of(context).colors.brightness;
    final ink = this.ink ?? ZhixinAccent.blue.primaryFor(brightness);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _SproutPainter(ink: ink, soil: ink.withValues(alpha: 0.35)),
      ),
    );
  }
}

/// 应用图标里的幼苗：两片叶、茎与土块，路径与启动图标的矢量文件一致。
/// 茎在土块上缘截断，半透明的土块盖住茎的下端，芽不压在土块上面；土块
/// 从上缘提亮到下缘压暗，像一块半透明的玻璃，顶缘不画白线。
class _SproutPainter extends CustomPainter {
  const _SproutPainter({required this.ink, required this.soil});

  final Color ink;
  final Color soil;

  /// 幼苗在 108 视口里的包围盒；缩放时以它的中心对齐标记中心。
  static const Rect _bounds = Rect.fromLTRB(33.75, 26, 74.25, 82);

  /// 土块的上缘，茎画到这一行为止。
  static const double _soilTop = 63;

  /// 土块的下缘。
  static const double _soilBottom = 82;

  /// 土块上缘提亮与下缘压暗各占的高度。
  static const double _glassBand = 8;

  static final Path _leftLeaf = Path()
    ..moveTo(53.75, 45)
    ..cubicTo(43.75, 45, 36.75, 39, 35.75, 30)
    ..cubicTo(45.75, 30, 52.75, 36, 53.75, 45)
    ..close();

  static final Path _rightLeaf = Path()
    ..moveTo(53.75, 44)
    ..cubicTo(64.75, 44, 72.75, 37, 74.25, 26)
    ..cubicTo(62.75, 26, 54.75, 33, 53.75, 44)
    ..close();

  static final Path _stem = Path()
    ..addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(51.75, 43, 55.75, 66),
        const Radius.circular(2),
      ),
    );

  static final Path _soil = Path()
    ..addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(33.75, 63, 73.75, 82),
        const Radius.circular(4.5),
      ),
    );

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.height / _bounds.height;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    canvas.translate(-_bounds.center.dx, -_bounds.center.dy);
    final paint = Paint()..color = ink;
    canvas.drawPath(_leftLeaf, paint);
    canvas.drawPath(_rightLeaf, paint);
    // 土块是半透明的，茎整段画完会从土块上透出来，看着像芽压在花盆上；
    // 按土块上缘截断，与 `ic_splash_sprout.xml` 的裁切一致。
    canvas.save();
    canvas.clipRect(
      Rect.fromLTRB(_bounds.left, _bounds.top, _bounds.right, _soilTop),
    );
    canvas.drawPath(_stem, paint);
    canvas.restore();
    paint.color = soil;
    canvas.drawPath(_soil, paint);
    _paintSoilGlass(canvas);
    canvas.restore();
  }

  /// 土块的玻璃质感：整块上缘提亮、下缘压暗，像一块半透明玻璃，顶缘不画
  /// 白线；取值与 `ic_splash_sprout.xml` 里的渐变一致。
  void _paintSoilGlass(Canvas canvas) {
    final sheen = Rect.fromLTRB(
      _bounds.left,
      _soilTop,
      _bounds.right,
      _soilTop + _glassBand,
    );
    final shade = Rect.fromLTRB(
      _bounds.left,
      _soilBottom - _glassBand,
      _bounds.right,
      _soilBottom,
    );
    canvas.save();
    canvas.clipPath(_soil);
    canvas.drawRect(
      sheen,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x38FFFFFF), Color(0x08FFFFFF), Color(0x00FFFFFF)],
          stops: [0.0, 0.5, 1.0],
        ).createShader(sheen),
    );
    canvas.drawRect(
      shade,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0x0F000000)],
        ).createShader(shade),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SproutPainter oldDelegate) =>
      oldDelegate.ink != ink || oldDelegate.soil != soil;
}

part of 'workspace_widgets.dart';

/// 与 Android 桌面图标和启动图共用 36 × 36 的图形坐标。
class ZhixinMark extends StatelessWidget {
  const ZhixinMark({super.key, this.size = 36});

  final double size;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: const _SproutPainter());
}

class _SproutPainter extends CustomPainter {
  const _SproutPainter();

  static final _background = RRect.fromRectAndRadius(
    const Rect.fromLTWH(0, 0, 36, 36),
    const Radius.circular(11),
  );

  static final _left = Path()
    ..moveTo(5.5, 13)
    ..cubicTo(12.5, 13, 16, 16.8, 16, 24)
    ..cubicTo(9.2, 24, 5.5, 20, 5.5, 13)
    ..close();

  static final _right = Path()
    ..moveTo(17.8, 27.5)
    ..cubicTo(17, 16.5, 19.2, 9.5, 29.2, 8.5)
    ..cubicTo(28.8, 16, 25.5, 20.5, 20.2, 21.5)
    ..cubicTo(20, 23.5, 20.1, 25.5, 20.3, 27.3)
    ..cubicTo(20.5, 29, 18, 29.2, 17.8, 27.5)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 36, size.height / 36);
    final paint = Paint();
    canvas.drawRRect(_background, paint..color = const Color(0xFF2059D4));
    canvas.drawPath(_left, paint..color = const Color(0xFF8CEADA));
    canvas.drawPath(_right, paint..color = const Color(0xFFFFFFFF));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SproutPainter oldDelegate) => false;
}

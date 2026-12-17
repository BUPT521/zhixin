part of 'workspace_widgets.dart';

/// 与研习本原型和 Android 启动图共用 36 × 36 的图形坐标。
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
    ..moveTo(6, 12)
    ..quadraticBezierTo(18, 12, 18, 24)
    ..quadraticBezierTo(6, 24, 6, 12)
    ..close();

  static final _right = Path()
    ..moveTo(18, 26)
    ..quadraticBezierTo(15, 9, 30, 7)
    ..quadraticBezierTo(29, 20, 20, 21)
    ..lineTo(20, 27)
    ..lineTo(18, 27)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 36, size.height / 36);
    final paint = Paint();
    canvas.drawRRect(_background, paint..color = const Color(0xFF245BE0));
    canvas.drawPath(_left, paint..color = const Color(0xFF9ED8FF));
    canvas.drawPath(_right, paint..color = const Color(0xFFFFFFFF));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SproutPainter oldDelegate) => false;
}

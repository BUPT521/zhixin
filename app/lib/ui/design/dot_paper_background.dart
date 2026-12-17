import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// 首页内容区最底下的一层点阵纸：顶部一段点，往下淡出到纯底色。
///
/// 知新是学习工具，点阵本、方格本是学生最熟的纸；点阵是平面的、单色的，不带
/// 渐变与光晕，换主题色、换深浅都不用另调色。点阵固定不随内容滚动，滚动时内容
/// 像在纸上滑过。
///
/// 颜色取次要文字 [ZhixinColors.onSurfaceVariant] 的 18%（深色 22%）：原先用
/// 容器描边 [ZhixinColors.outlineVariant]，浅色下与页面底色只差八级，点径又只有
/// 1.2，画出来看不见。点径 2、间距 20，压在浅灰或纯黑的页面上都分得出来，又
/// 不抢卡片里的字。
///
/// 只铺在顶部约 [band] 个逻辑像素的范围里，之后 [fade] 个像素内收到零，下半屏
/// 回到纯底色，列表和输入条后面是干净的。系统开“高对比度”或“减少透明度”时
/// 不画这一层。
class DotPaperBackground extends StatelessWidget {
  const DotPaperBackground({super.key, this.band = 280, this.fade = 120});

  /// 点阵铺满的高度。
  final double band;

  /// 从满强度收到零所用的高度。
  final double fade;

  @override
  Widget build(BuildContext context) {
    if (context.reduceTransparency) return const SizedBox.shrink();
    final theme = context.zhixin;
    final color = theme.colors.onSurfaceVariant.withValues(
      alpha: context.isLight ? 0.18 : 0.22,
    );
    return IgnorePointer(
      child: SizedBox.expand(
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _DotPaperPainter(color: color, band: band, fade: fade),
          ),
        ),
      ),
    );
  }
}

/// 点阵的绘制：点径 2、间距 20，只画顶部一段，向下按透明度收到零。
///
/// 只比较颜色与两段高度，主题切换或尺寸变化才重画；滚动时不重画。
class _DotPaperPainter extends CustomPainter {
  const _DotPaperPainter({
    required this.color,
    required this.band,
    required this.fade,
  });

  final Color color;
  final double band;
  final double fade;

  static const double _spacing = 20;
  static const double _radius = 1;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final paint = Paint()..color = color;
    final stop = band + fade;
    for (var y = _spacing / 2; y < stop && y < size.height; y += _spacing) {
      final factor = y <= band ? 1.0 : 1 - (y - band) / fade;
      if (factor <= 0) continue;
      paint.color = color.withValues(alpha: color.a * factor);
      for (var x = _spacing / 2; x < size.width; x += _spacing) {
        canvas.drawCircle(Offset(x, y), _radius, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DotPaperPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.band != band ||
      oldDelegate.fade != fade;
}

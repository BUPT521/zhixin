import 'dart:ui'
    show
        Canvas,
        Color,
        Offset,
        Paint,
        PictureRecorder,
        Rect,
        Size,
        TextDirection;

import 'package:material_ui/material_ui.dart';

/// 首帧后的空闲预热：把二级页面推入与讨论正文的首次绘制提前走一遍。
///
/// 首次打开讨论时出现过单帧光栅 144.7ms（同一场景复测 14.7ms），属于字形图集与
/// 渲染管线的一次性准备；二级页面推入也在首帧才第一次走整页透明度层。这里在
/// 液态玻璃预热之后用同一段空闲时间排一段中文标题与正文，再给整页开一层透明度
/// 并位移，最后把这张图真正光栅化出来，让管线与字形图集在用户操作之前就绪。
abstract final class InterfaceWarmup {
  static bool _warmedUp = false;

  /// 按常见手机的逻辑像素取一屏，光栅化一次就够让管线与字形图集就绪。
  static const Size _pageSize = Size(360, 780);

  static Future<void> warm() async {
    if (_warmedUp) return;
    _warmedUp = true;
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    const pageRect = Rect.fromLTWH(0, 0, 360, 780);
    // 与二级页面推入时相同的整页透明度层与右移。
    canvas.saveLayer(pageRect, Paint()..color = const Color(0xB3FFFFFF));
    canvas.translate(12, 0);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 348, 780),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    final title = TextPainter(
      text: const TextSpan(
        text: '数据版本与用户须知',
        style: TextStyle(
          fontSize: 26,
          height: 1.3,
          fontWeight: FontWeight.w600,
          color: Color(0xFF1A1A1A),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 316);
    title.paint(canvas, const Offset(16, 24));
    final body = TextPainter(
      text: const TextSpan(
        text:
            '每次改动、复盘与学习记录都保存在本机；打开讨论、记录与材料时，'
            '正文按段落排版并缓存已经完成的部分，滚到新的段落再补后面的内容。',
        style: TextStyle(fontSize: 16, height: 1.6, color: Color(0xFF333333)),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 316);
    body.paint(canvas, const Offset(16, 96));
    title.dispose();
    body.dispose();
    canvas.restore();
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(
        _pageSize.width.toInt(),
        _pageSize.height.toInt(),
      );
      image.dispose();
    } catch (_) {
      // 无图形上下文环境（如纯逻辑测试）跳过光栅预热。
    } finally {
      picture.dispose();
    }
  }
}

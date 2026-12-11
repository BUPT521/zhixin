import 'dart:math' as math;

import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import 'package:url_launcher/url_launcher.dart';

import 'zhixin_toast.dart';

/// 回答正文的 Markdown 渲染，流式与完成态共用这一处配置。
///
/// 完成态才套选择区，生成过程中不套，避免每个分片重建选择区域；模型输出
/// 里的 HTML 不解析，防止标签在回答里触发网络请求；`$...$` 按公式渲染。
/// Markdown 图片也不自动加载，只显示文字提示，用户点击后才交给系统浏览器，
/// 因为默认实现会立即请求图片地址，打开历史讨论时就可能访问模型服务之外的地址。
class MarkdownText extends StatelessWidget {
  const MarkdownText(
    this.text, {
    super.key,
    this.streaming = false,
    this.large = false,
  });

  final String text;
  final bool streaming;

  /// 完整回答用大一号的正文，长讲解在手机上不会太密；短摘要仍用正文尺寸。
  final bool large;

  @override
  Widget build(BuildContext context) {
    // 保持同一个 GptMarkdown 在树中，让它复用已排版的段落并更新尾段。
    // 整份原文一次传入，跨行列表、围栏和全篇引用定义由同一个解析器处理。
    final theme = context.zhixin;
    final markdown = GptMarkdown(
      text,
      style: large ? theme.text.bodyLarge : theme.text.bodyMedium,
      isStreaming: streaming,
      html: false,
      useDollarSignsForLatex: true,
      imageBuilder: _blockedImage,
      onLinkTap: (url, _) => _openLink(context, url),
    );
    if (!streaming) return SelectionArea(child: markdown);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        markdown,
        Padding(
          padding: EdgeInsets.only(top: theme.space.sm),
          child: const StreamingHint(),
        ),
      ],
    );
  }

  Widget _blockedImage(
    BuildContext context,
    String url,
    double? width,
    double? height,
  ) {
    final uri = Uri.tryParse(url);
    final openable =
        uri != null && (uri.scheme == 'https' || uri.scheme == 'http');
    final theme = context.zhixin;
    return Semantics(
      label: openable ? '外链图片未加载，点击打开' : '图片未加载',
      button: openable,
      child: GestureDetector(
        onTap: openable ? () => _openLink(context, url) : null,
        child: PressFeedback.dim(
          enabled: openable,
          child: Text(
            openable ? '[外链图片：点击打开]' : '[图片未加载]',
            style: theme.text.bodySmall.copyWith(
              color: openable
                  ? theme.colors.primary
                  : theme.colors.onSurfaceVariant,
              decoration: openable ? TextDecoration.underline : null,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openLink(BuildContext context, String url) async {
    final uri = Uri.tryParse(url);
    final supported =
        uri != null &&
        (uri.scheme == 'https' ||
            uri.scheme == 'http' ||
            uri.scheme == 'mailto');
    if (!supported) {
      _notice(context, '这个链接的格式不支持打开');
      return;
    }
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && context.mounted) {
        _notice(context, '没有可以打开这个链接的应用');
      }
    } catch (_) {
      if (context.mounted) _notice(context, '没有可以打开这个链接的应用');
    }
  }

  void _notice(BuildContext context, String message) {
    if (!context.mounted) return;
    showToast(context, message);
  }
}

/// 生成中的三点提示：放在正文末尾，长回答在中段也能看出还在生成。
///
/// 三点用 [CustomPainter] 画，透明度写进画笔颜色，每帧只重画这一小块，
/// 不重建组件，也不带着所在的回答气泡一起重画。
class StreamingHint extends StatefulWidget {
  const StreamingHint({super.key});

  @override
  State<StreamingHint> createState() => _StreamingHintState();
}

class _StreamingHintState extends State<StreamingHint>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: context.zhixin.motion.streaming,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.reduceMotion) {
      _controller.stop();
      _controller.value = 0;
      return;
    }
    _controller.duration = context.zhixin.motion.streaming;
    if (!_controller.isAnimating) _controller.repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = context.zhixin.colors.onSurfaceVariant;
    final reduced = context.reduceMotion;
    return Semantics(
      label: '正在生成回答',
      child: RepaintBoundary(
        child: CustomPaint(
          size: const Size(_dotSize * 3 + _dotGap * 2, _dotSize),
          painter: _StreamingDotsPainter(
            progress: _controller,
            color: color,
            reduced: reduced,
          ),
        ),
      ),
    );
  }
}

/// 每个点的直径与点之间的间隔；与原来三个 5 像素圆点、间隔 3 像素一致。
const double _dotSize = 5;
const double _dotGap = 3;

/// 三点提示的画笔：亮度按相位错开，每帧只重画这一小块。
class _StreamingDotsPainter extends CustomPainter {
  _StreamingDotsPainter({
    required this.progress,
    required this.color,
    required this.reduced,
  }) : super(repaint: progress);

  final Animation<double> progress;
  final Color color;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..style = PaintingStyle.fill;
    for (var index = 0; index < 3; index++) {
      if (reduced) {
        // 减少动态效果时静止绘制三颗均匀可见的圆点，避免停在某个相位导致单点过淡。
        paint.color = color.withValues(alpha: 0.6);
      } else {
        // 余弦钟形波平方让波峰更集中、波谷更柔和，三点依次亮起的节奏更清晰。
        final phase = (progress.value - index / 3) % 1;
        final wave = (1 - math.cos(phase * 2 * math.pi)) / 2;
        paint.color = color.withValues(alpha: 0.22 + 0.78 * wave * wave);
      }
      canvas.drawCircle(
        Offset(index * (_dotSize + _dotGap) + _dotSize / 2, size.height / 2),
        _dotSize / 2,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_StreamingDotsPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.reduced != reduced;
}

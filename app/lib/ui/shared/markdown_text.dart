import 'dart:math' as math;

import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../ai/llm_client.dart';
import 'streaming_markdown.dart';
import 'streaming_reply.dart';
import '../design/theme.dart';
import '../design/zhixin_toast.dart';

/// 回答正文的 Markdown 渲染，流式与完成态共用同一套解析与样式配置。
///
/// 完成态才套选择区，生成过程中不套，避免每个分片重建选择区域；模型输出
/// 里的 HTML 不解析，防止标签在回答里触发网络请求；`$...$` 按公式渲染。
/// 流式期间在开启动态效果时采用中文按字柔和渐显与块级平滑展开；结尾收束阶段
/// 会将末尾三点指示柔和淡出，再衔接正式消息。
class MarkdownText extends StatelessWidget {
  const MarkdownText(
    this.text, {
    super.key,
    this.streaming = false,
    this.large = false,
    this.phase,
    this.settling = false,
    this.fadeBudget,
  });

  final String text;
  final bool streaming;

  /// 完整回答用大一号的正文，长讲解在手机上不会太密；短摘要仍用正文尺寸。
  final bool large;

  /// 生成中的回答阶段；当正文已出现但模型临时转入查阅资料时给出温和提示。
  final AnswerPhase? phase;

  /// 流式正文已收完，正在等待末段字符淡入落定；此时将末尾三点柔和淡出。
  final bool settling;
  final FadeBudget? fadeBudget;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final textStyle = large ? theme.text.bodyLarge : theme.text.bodyMedium;
    if (!streaming) {
      return SelectionArea(
        child: GptMarkdown(
          text,
          style: textStyle,
          isStreaming: false,
          html: false,
          useDollarSignsForLatex: true,
          imageBuilder: _blockedImage,
          onLinkTap: (url, _) => _openLink(context, url),
        ),
      );
    }

    final Widget markdown;
    if (context.reduceMotion) {
      markdown = GptMarkdown(
        text,
        style: textStyle,
        isStreaming: true,
        html: false,
        useDollarSignsForLatex: true,
        imageBuilder: _blockedImage,
        onLinkTap: (url, _) => _openLink(context, url),
      );
    } else {
      markdown = StreamingMarkdownBody(
        fadeBudget: settling ? fadeBudget : null,
        text: text,
        useDollarSignsForLatex: true,
        config: GptMarkdownConfig(
          style: textStyle,
          html: false,
          imageBuilder: _blockedImage,
          onLinkTap: (url, _) => _openLink(context, url),
        ),
      );
    }

    final showReading = !settling && phase == AnswerPhase.reading;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        markdown,
        Padding(
          padding: EdgeInsets.only(top: theme.space.sm),
          child: _StreamingFooter(
            visible: !settling,
            statusLabel: showReading ? answerPhaseLabel(phase!) : null,
          ),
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

/// 生成首字前的统一等待提示：三点呼吸动效配合平滑切换的阶段文字。
class StreamingWaitingIndicator extends StatelessWidget {
  const StreamingWaitingIndicator({super.key, this.label = '正在回答'});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Row(
      children: [
        const StreamingHint(),
        SizedBox(width: theme.space.sm),
        Expanded(
          child: AnimatedLabel(
            label,
            alignment: Alignment.centerLeft,
            textAlign: TextAlign.start,
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class _StreamingFooter extends StatefulWidget {
  const _StreamingFooter({required this.visible, this.statusLabel});

  final bool visible;
  final String? statusLabel;

  @override
  State<_StreamingFooter> createState() => _StreamingFooterState();
}

class _StreamingFooterState extends State<_StreamingFooter>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    value: widget.visible ? 1.0 : 0.0,
  );
  late final CurvedAnimation _opacity = CurvedAnimation(
    parent: _fade,
    curve: const ZhixinMotion().exit,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.reduceMotion) {
      _fade.value = widget.visible ? 1.0 : 0.0;
    }
  }

  @override
  void didUpdateWidget(covariant _StreamingFooter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible == widget.visible) return;
    final duration = context.motionOf(context.zhixin.motion.fast);
    if (duration == Duration.zero) {
      _fade.value = widget.visible ? 1.0 : 0.0;
      return;
    }
    _fade.duration = duration;
    if (widget.visible) {
      _fade.forward();
    } else {
      _fade.reverse();
    }
  }

  @override
  void dispose() {
    _opacity.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final status = widget.statusLabel;
    return AnimatedBuilder(
      animation: _opacity,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          StreamingHint(opacity: _opacity),
          if (status != null) ...[
            SizedBox(width: theme.space.sm),
            Flexible(
              child: AnimatedLabel(
                status,
                alignment: Alignment.centerLeft,
                textAlign: TextAlign.start,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ],
      ),
      builder: (context, child) => child!,
    );
  }
}

/// 生成中的三点提示：放在正文末尾，长回答在中段也能看出还在生成。
///
/// 三点用 [CustomPainter] 画，透明度与微幅半径呼吸写进绘制通道，每帧只重画
/// 这一小块，不重建组件，也不带着所在的回答气泡一起重画。
class StreamingHint extends StatefulWidget {
  const StreamingHint({super.key, this.opacity});

  /// 外层传入的渐显/淡出进度；为空时按完全不透明绘制。
  final Animation<double>? opacity;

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
            opacity: widget.opacity,
          ),
        ),
      ),
    );
  }
}

/// 每个点的直径与点之间的间隔；与原来三个 5 像素圆点、间隔 3.5 像素协调。
const double _dotSize = 5;
const double _dotGap = 3.5;

/// 三点提示的画笔：亮度与尺寸按相位温和错开，每帧只重画这一小块。
class _StreamingDotsPainter extends CustomPainter {
  _StreamingDotsPainter({
    required this.progress,
    required this.color,
    required this.reduced,
    this.opacity,
  }) : super(
         repaint: opacity == null
             ? progress
             : Listenable.merge([progress, opacity]),
       );

  final Animation<double> progress;
  final Color color;
  final bool reduced;
  final Animation<double>? opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final fade = (opacity?.value ?? 1.0).clamp(0.0, 1.0);
    if (fade <= 0.0) return;
    final paint = Paint()..style = PaintingStyle.fill;
    for (var index = 0; index < 3; index++) {
      final double radius;
      if (reduced) {
        // 减少动态效果时静止绘制三颗均匀可见的圆点，避免停在某个相位导致单点过淡。
        paint.color = color.withValues(alpha: 0.6 * fade);
        radius = _dotSize / 2;
      } else {
        // 余弦钟形波平方让波峰更集中、波谷更柔和，配合微幅半径起伏呈现呼吸节奏。
        final phase = (progress.value - index / 3) % 1;
        final wave = (1 - math.cos(phase * 2 * math.pi)) / 2;
        final crest = wave * wave;
        paint.color = color.withValues(alpha: (0.24 + 0.76 * crest) * fade);
        radius = (_dotSize / 2) * (0.86 + 0.14 * crest);
      }
      canvas.drawCircle(
        Offset(index * (_dotSize + _dotGap) + _dotSize / 2, size.height / 2),
        radius,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_StreamingDotsPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.reduced != reduced ||
      oldDelegate.opacity != opacity;
}

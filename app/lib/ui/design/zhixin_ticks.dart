import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../domain/models/question.dart';
import 'theme.dart';

/// 一组等宽短条组成的刻度。
///
/// 刻度只负责把数量画出来；旁边必须同时有文字说明，读屏不逐格播报。未达到的
/// 格子取主色 14% 浅底，达到的格子取主色实色。第一次出现时直接显示最终状态，
/// 之后数量变化才按 120 毫秒、逐格错开 30 毫秒填上；系统开启“减少动态效果”
/// 时直接切到终态。
class ZhixinTicks extends StatefulWidget {
  const ZhixinTicks({
    super.key,
    required this.count,
    required this.filled,
    this.width = 14,
    this.height = 6,
    this.gap = 3,
    this.radius = 1.5,
    this.activeColor,
    this.trackColor,
    this.semanticLabel,
    this.stagger = const Duration(milliseconds: 30),
    this.duration = const Duration(milliseconds: 120),
  });

  /// 一共多少格。
  final int count;

  /// 当前达到多少格，超过 [count] 时按填满处理。
  final int filled;
  final double width;
  final double height;
  final double gap;
  final double radius;
  final Color? activeColor;
  final Color? trackColor;
  final String? semanticLabel;
  final Duration stagger;
  final Duration duration;

  @override
  State<ZhixinTicks> createState() => _ZhixinTicksState();
}

class _ZhixinTicksState extends State<ZhixinTicks>
    with SingleTickerProviderStateMixin {
  late List<double> _from;
  late List<double> _to;
  AnimationController? _controller;
  int _totalUs = 0;
  int _animStaggerUs = 0;
  int _animDurationUs = 0;
  int _paintVersion = 0;

  @override
  void initState() {
    super.initState();
    final count = math.max(0, widget.count);
    final filled = widget.filled.clamp(0, count);
    _from = List<double>.generate(count, (i) => i < filled ? 1.0 : 0.0);
    _to = List<double>.of(_from);
  }

  double _levelAt(int index, double progress) {
    final from = _from[index];
    final to = _to[index];
    if (from == to || _totalUs <= 0 || progress >= 1.0) return to;
    final elapsedUs = progress * _totalUs;
    final startUs = index * _animStaggerUs;
    final localT = _animDurationUs <= 0
        ? (elapsedUs >= startUs ? 1.0 : 0.0)
        : ((elapsedUs - startUs) / _animDurationUs).clamp(0.0, 1.0);
    final eased = Curves.easeOut.transform(localT);
    return from + (to - from) * eased;
  }

  @override
  void didUpdateWidget(covariant ZhixinTicks oldWidget) {
    super.didUpdateWidget(oldWidget);
    final count = math.max(0, widget.count);
    final filled = widget.filled.clamp(0, count);
    final oldFilled = oldWidget.filled.clamp(0, math.max(0, oldWidget.count));
    if (oldWidget.count == widget.count && oldFilled == filled) return;

    final progress = _controller?.value ?? 1.0;
    final running = _controller?.isAnimating ?? false;
    final nextFrom = List<double>.generate(count, (i) {
      if (i >= _to.length) return i < filled ? 1.0 : 0.0;
      return running ? _levelAt(i, progress) : _to[i];
    });
    final nextTo = List<double>.generate(count, (i) => i < filled ? 1.0 : 0.0);

    _from = nextFrom;
    _to = nextTo;
    _paintVersion++;

    final reduceMotion = context.reduceMotion;
    final duration = reduceMotion ? Duration.zero : widget.duration;
    if (duration == Duration.zero) {
      _controller?.stop();
      _from = List<double>.of(_to);
      _totalUs = 0;
      return;
    }

    final staggerUs = reduceMotion ? 0 : widget.stagger.inMicroseconds;
    final durationUs = duration.inMicroseconds;
    var maxEndUs = 0;
    var changed = false;
    for (var i = 0; i < count; i++) {
      if (_from[i] == _to[i]) continue;
      changed = true;
      final endUs = i * staggerUs + durationUs;
      if (endUs > maxEndUs) maxEndUs = endUs;
    }
    if (!changed || maxEndUs <= 0) {
      _controller?.stop();
      _from = List<double>.of(_to);
      _totalUs = 0;
      return;
    }

    final controller = _controller ??= AnimationController(vsync: this);
    _animStaggerUs = staggerUs;
    _animDurationUs = durationUs;
    _totalUs = maxEndUs;
    controller
      ..duration = Duration(microseconds: maxEndUs)
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final active = widget.activeColor ?? theme.colors.primary;
    final track = widget.trackColor ?? active.withValues(alpha: 0.14);
    final count = math.max(0, widget.count);
    final totalWidth = count == 0
        ? 0.0
        : count * widget.width + (count - 1) * widget.gap;
    final painted = count == 0
        ? const SizedBox.shrink()
        : SizedBox(
            width: totalWidth,
            height: widget.height,
            child: CustomPaint(
              painter: _TicksPainter(
                repaint: _controller,
                version: _paintVersion,
                count: count,
                from: _from,
                to: _to,
                width: widget.width,
                height: widget.height,
                gap: widget.gap,
                radius: widget.radius,
                activeColor: active,
                trackColor: track,
                totalUs: _totalUs,
                staggerUs: _animStaggerUs,
                durationUs: _animDurationUs,
                rtl: Directionality.of(context) == TextDirection.rtl,
              ),
            ),
          );
    final label = widget.semanticLabel;
    if (label == null) return ExcludeSemantics(child: painted);
    return Semantics(
      label: label,
      container: true,
      child: ExcludeSemantics(child: painted),
    );
  }
}

class _TicksPainter extends CustomPainter {
  _TicksPainter({
    required this.repaint,
    required this.version,
    required this.count,
    required this.from,
    required this.to,
    required this.width,
    required this.height,
    required this.gap,
    required this.radius,
    required this.activeColor,
    required this.trackColor,
    required this.totalUs,
    required this.staggerUs,
    required this.durationUs,
    required this.rtl,
  }) : super(repaint: repaint);

  final Animation<double>? repaint;
  final int version;
  final int count;
  final List<double> from;
  final List<double> to;
  final double width;
  final double height;
  final double gap;
  final double radius;
  final Color activeColor;
  final Color trackColor;
  final int totalUs;
  final int staggerUs;
  final int durationUs;
  final bool rtl;
  final Paint _paint = Paint()..style = PaintingStyle.fill;

  @override
  void paint(Canvas canvas, Size size) {
    final progress = repaint?.value ?? 1.0;
    final step = width + gap;
    final corner = radius > 0 ? Radius.circular(radius) : Radius.zero;
    for (var i = 0; i < count; i++) {
      final start = from[i];
      final end = to[i];
      final double level;
      if (start == end || totalUs <= 0 || progress >= 1.0) {
        level = end;
      } else {
        final elapsedUs = progress * totalUs;
        final startUs = i * staggerUs;
        final localT = durationUs <= 0
            ? (elapsedUs >= startUs ? 1.0 : 0.0)
            : ((elapsedUs - startUs) / durationUs).clamp(0.0, 1.0);
        level = start + (end - start) * Curves.easeOut.transform(localT);
      }
      _paint.color = level <= 0.0
          ? trackColor
          : level >= 1.0
          ? activeColor
          : Color.lerp(trackColor, activeColor, level)!;
      final left = rtl ? (count - 1 - i) * step : i * step;
      final rect = Rect.fromLTWH(left, 0, width, height);
      if (radius > 0) {
        canvas.drawRRect(RRect.fromRectAndRadius(rect, corner), _paint);
      } else {
        canvas.drawRect(rect, _paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TicksPainter oldDelegate) =>
      oldDelegate.version != version ||
      oldDelegate.repaint != repaint ||
      oldDelegate.count != count ||
      oldDelegate.width != width ||
      oldDelegate.height != height ||
      oldDelegate.gap != gap ||
      oldDelegate.radius != radius ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.totalUs != totalUs ||
      oldDelegate.staggerUs != staggerUs ||
      oldDelegate.durationUs != durationUs ||
      oldDelegate.rtl != rtl;
}

/// 掌握度四格：未掌握一格、模糊两格、基本掌握三格、已掌握四格。
///
/// 传入 [onChanged] 时每格变成可点区域，点按高度至少 48 dp；列表里的紧凑刻度
/// 不接手势，由所在整行承担点按。
class ZhixinMasteryTicks extends StatelessWidget {
  const ZhixinMasteryTicks({
    super.key,
    required this.mastery,
    this.compact = false,
    this.onChanged,
    this.width = 14,
    this.height = 6,
    this.gap = 3,
  });

  final QuestionMastery mastery;
  final bool compact;
  final ValueChanged<QuestionMastery>? onChanged;
  final double width;
  final double height;
  final double gap;

  static const List<QuestionMastery> levels = [
    QuestionMastery.unmastered,
    QuestionMastery.vague,
    QuestionMastery.basic,
    QuestionMastery.mastered,
  ];

  /// 当前掌握度对应的格数，从 1 起算。
  static int filledFor(QuestionMastery mastery) => switch (mastery) {
    QuestionMastery.unmastered => 1,
    QuestionMastery.vague => 2,
    QuestionMastery.basic => 3,
    QuestionMastery.mastered => 4,
    QuestionMastery.unknown => 1,
  };

  @override
  Widget build(BuildContext context) {
    final label = mastery == QuestionMastery.unknown ? '未掌握' : mastery.label;
    final tickWidth = compact ? math.min(width, 8.0) : width;
    final tickHeight = compact ? math.min(height, 5.0) : height;
    final tickGap = compact ? math.min(gap, 3.0) : gap;
    final ticks = ZhixinTicks(
      count: 4,
      filled: filledFor(mastery),
      width: tickWidth,
      height: tickHeight,
      gap: tickGap,
      semanticLabel: '掌握度 $label',
    );
    final onChanged = this.onChanged;
    if (onChanged == null || compact) return ticks;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < levels.length; i++)
          // 每格都留出 48×48 的点按区域；视觉上的刻度仍居中，不随命中区域拉宽。
          SizedBox(
            width: 48,
            height: 48,
            child: Semantics(
              button: true,
              selected: i + 1 == filledFor(mastery),
              label: levels[i].label,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(levels[i]),
                child: Center(
                  child: ZhixinTicks(
                    count: 1,
                    filled: i + 1 == filledFor(mastery) ? 1 : 0,
                    width: math.max(width, 22),
                    height: math.max(height, 8),
                    radius: i == 0 || i + 1 == filledFor(mastery) ? 2 : 1.5,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 一轮十格的复习进度；[done] 是本轮已经做完的题数。
class ZhixinReviewTicks extends StatelessWidget {
  const ZhixinReviewTicks({
    super.key,
    required this.done,
    this.total = 10,
    this.width = 20,
    this.height = 8,
    this.gap = 3,
  });

  final int done;
  final int total;
  final double width;
  final double height;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return ZhixinTicks(
      count: total,
      filled: done,
      width: width,
      height: height,
      gap: gap,
      radius: 2,
      semanticLabel: '本轮 $done / $total',
    );
  }
}

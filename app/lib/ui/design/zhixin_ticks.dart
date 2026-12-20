import 'dart:async';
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

class _ZhixinTicksState extends State<ZhixinTicks> {
  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final active = widget.activeColor ?? theme.colors.primary;
    final track = widget.trackColor ?? active.withValues(alpha: 0.14);
    final filled = widget.filled.clamp(0, widget.count);
    final reduceMotion = context.reduceMotion;
    final bars = <Widget>[];
    for (var i = 0; i < widget.count; i++) {
      bars.add(
        _TickBar(
          key: ValueKey(i),
          width: widget.width,
          height: widget.height,
          radius: widget.radius,
          activeColor: active,
          trackColor: track,
          filled: i < filled,
          delay: reduceMotion ? Duration.zero : widget.stagger * i,
          duration: reduceMotion ? Duration.zero : widget.duration,
        ),
      );
      if (i != widget.count - 1) {
        bars.add(SizedBox(width: widget.gap));
      }
    }
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: bars,
    );
    final label = widget.semanticLabel;
    if (label == null) return ExcludeSemantics(child: row);
    return Semantics(
      label: label,
      container: true,
      child: ExcludeSemantics(child: row),
    );
  }
}

class _TickBar extends StatefulWidget {
  const _TickBar({
    super.key,
    required this.width,
    required this.height,
    required this.radius,
    required this.activeColor,
    required this.trackColor,
    required this.filled,
    required this.delay,
    required this.duration,
  });

  final double width;
  final double height;
  final double radius;
  final Color activeColor;
  final Color trackColor;
  final bool filled;
  final Duration delay;
  final Duration duration;

  @override
  State<_TickBar> createState() => _TickBarState();
}

class _TickBarState extends State<_TickBar> {
  late bool _shown;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _shown = widget.filled;
  }

  @override
  void didUpdateWidget(covariant _TickBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filled == widget.filled) return;
    _timer?.cancel();
    if (widget.duration == Duration.zero) {
      _shown = widget.filled;
      return;
    }
    _timer = Timer(widget.delay, () {
      if (mounted) setState(() => _shown = widget.filled);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: widget.duration,
      curve: Curves.easeOut,
      width: widget.width,
      height: widget.height,
      decoration: BoxDecoration(
        color: _shown ? widget.activeColor : widget.trackColor,
        borderRadius: BorderRadius.circular(widget.radius),
      ),
    );
  }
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

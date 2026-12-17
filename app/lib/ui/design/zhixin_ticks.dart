import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../domain/models/question.dart';
import '../../domain/models/study.dart';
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

/// 提示阶梯五格：已交付到 L1–L5 的层级依次填满，失败或取消不填。
class ZhixinHintTicks extends StatelessWidget {
  const ZhixinHintTicks({
    super.key,
    required this.level,
    this.width = 26,
    this.height = 8,
    this.gap = 4,
  });

  final int level;
  final double width;
  final double height;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final active = theme.colors.attention;
    final track = Color.alphaBlend(
      active.withValues(alpha: 0.16),
      theme.colors.card,
    );
    final filled = level.clamp(0, maxHintLevelLimit);
    return ZhixinTicks(
      count: maxHintLevelLimit,
      filled: filled,
      width: width,
      height: height,
      gap: gap,
      radius: 2,
      activeColor: active,
      trackColor: track,
      semanticLabel: filled == 0 ? '还没用提示' : '已用到 L$filled',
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

/// 今日学习时间条。
///
/// 横轴从每日截止时刻（默认 4:00）延伸到此刻，三条时长记录按真实时段画在
/// 轴上：阅读与讨论用主色半透明、专注用主色实色；补录没有真实时刻，统一从
/// 末端向左排在“现在”之前，用斜线底纹标出，图例里注明不计时刻。
class ZhixinStudyTimeBar extends StatelessWidget {
  const ZhixinStudyTimeBar({
    super.key,
    required this.logs,
    required this.dayStart,
    required this.now,
    this.showLegend = true,
  });

  final List<StudyLog> logs;
  final DateTime dayStart;
  final DateTime now;
  final bool showLegend;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final spanSeconds = now.difference(dayStart).inSeconds;
    final totalSeconds = math.max(spanSeconds, 60);
    final active = theme.colors.primary.withValues(alpha: 0.55);
    final focus = theme.colors.primary;
    final manual = logs
        .where((log) => log.mode == StudyLogMode.manual)
        .toList(growable: false);
    final dayEnd = DateTime(
      dayStart.year,
      dayStart.month,
      dayStart.day + 1,
      dayStart.hour,
      dayStart.minute,
    );
    int todaySecondsOf(StudyLog log) {
      final start = log.startedAt.isAfter(dayStart) ? log.startedAt : dayStart;
      final end = log.endedAt.isBefore(dayEnd) ? log.endedAt : dayEnd;
      final seconds = end.difference(start).inSeconds;
      if (seconds <= 0) return 0;
      return seconds > log.durationSeconds ? log.durationSeconds : seconds;
    }

    final totalSecondsToday = logs.fold<int>(
      0,
      (sum, log) => sum + todaySecondsOf(log),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: '今日学习时间分布，共 ${(totalSecondsToday / 60).ceil()} 分钟',
          child: ExcludeSemantics(
            child: SizedBox(
              height: 10,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final children = <Widget>[];
                  for (final log in logs) {
                    if (log.mode == StudyLogMode.manual) continue;
                    final start = _clamp(log.startedAt, dayStart, now);
                    final end = _clamp(log.endedAt, dayStart, now);
                    final left =
                        start.difference(dayStart).inSeconds / totalSeconds;
                    var right =
                        end.difference(dayStart).inSeconds / totalSeconds;
                    if (right < left) right = left;
                    final segmentWidth = math.max(
                      2.0,
                      math.min((right - left) * width, width),
                    );
                    children.add(
                      Positioned(
                        left: (left * width).clamp(0.0, width - segmentWidth),
                        top: 0,
                        bottom: 0,
                        width: segmentWidth,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: log.mode == StudyLogMode.focus
                                ? focus
                                : active,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    );
                  }
                  // 补录从末端向左排，避免与真实时刻混在一起。
                  var cursor = 1.0;
                  for (final log in manual) {
                    final segment = (todaySecondsOf(log) / totalSeconds).clamp(
                      0.01,
                      0.5,
                    );
                    final left = math.max(0.0, cursor - segment);
                    children.add(
                      Positioned(
                        left: left * width,
                        top: 0,
                        bottom: 0,
                        width: (cursor - left) * width,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: CustomPaint(
                            painter: _HatchPainter(color: active),
                          ),
                        ),
                      ),
                    );
                    cursor = left;
                  }
                  return Stack(
                    clipBehavior: Clip.hardEdge,
                    children: [
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: theme.colors.surfaceContainerHigh.withValues(
                              alpha: 0.7,
                            ),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                      ...children,
                      Positioned(
                        right: 0,
                        top: -3,
                        bottom: -3,
                        width: 2,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: theme.colors.onSurface,
                            borderRadius: BorderRadius.circular(1),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(_clock(dayStart), style: _axisStyle(theme)),
            Text(
              _clock(dayStart.add(Duration(seconds: spanSeconds ~/ 2))),
              style: _axisStyle(theme),
            ),
            Text('现在', style: _axisStyle(theme)),
          ],
        ),
        if (showLegend) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              _Legend(color: active, label: '阅读与讨论'),
              _Legend(color: focus, label: '专注'),
              if (manual.isNotEmpty)
                _Legend(
                  painter: _HatchPainter(color: active),
                  label: '补录（不计时刻）',
                ),
            ],
          ),
        ],
      ],
    );
  }

  static String _clock(DateTime time) {
    final local = time.toLocal();
    return '${local.hour}:${local.minute.toString().padLeft(2, '0')}';
  }

  static TextStyle _axisStyle(ZhixinTheme theme) =>
      theme.text.labelSmall.copyWith(
        color: theme.colors.onSurfaceVariant.withValues(alpha: 0.75),
        fontFeatures: theme.text.figures.fontFeatures,
      );
}

class _Legend extends StatelessWidget {
  const _Legend({this.color, required this.label, this.painter});

  final Color? color;
  final CustomPainter? painter;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 10,
          height: 6,
          child: painter == null
              ? DecoratedBox(
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(1.5),
                  ),
                )
              : CustomPaint(painter: painter),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: theme.text.labelSmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _HatchPainter extends CustomPainter {
  _HatchPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2;
    for (var x = -size.height; x < size.width + size.height; x += 5) {
      canvas.drawLine(
        Offset(x, size.height),
        Offset(x + size.height, 0),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _HatchPainter oldDelegate) =>
      oldDelegate.color != color;
}

DateTime _clamp(DateTime value, DateTime start, DateTime end) {
  if (value.isBefore(start)) return start;
  if (value.isAfter(end)) return end;
  return value;
}

/// 掌握度分布条与下方四组计数。
///
/// 四段由浅到深对应未掌握、模糊、基本掌握、已掌握，段宽按题数分配；没有题时
/// 四段等宽浅底，避免除以零，也不画出误导性的占比。下方每列同时写数字与
/// 名称，读屏读的是完整文字。
class ZhixinMasteryDistribution extends StatelessWidget {
  const ZhixinMasteryDistribution({
    super.key,
    required this.counts,
    this.height = 14,
    this.showLabels = true,
  });

  final Map<QuestionMastery, int> counts;
  final double height;
  final bool showLabels;

  static const List<QuestionMastery> levels = [
    QuestionMastery.unmastered,
    QuestionMastery.vague,
    QuestionMastery.basic,
    QuestionMastery.mastered,
  ];

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final primary = theme.colors.primary;
    final shades = [
      primary.withValues(alpha: 0.22),
      primary.withValues(alpha: 0.46),
      primary.withValues(alpha: 0.74),
      primary,
    ];
    final values = [for (final level in levels) counts[level] ?? 0];
    final total = values.fold<int>(0, (sum, value) => sum + value);
    final children = <Widget>[];
    if (total == 0) {
      for (var i = 0; i < levels.length; i++) {
        if (i != 0) children.add(const SizedBox(width: 2));
        children.add(
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        );
      }
    } else {
      for (var i = 0; i < levels.length; i++) {
        if (values[i] == 0) continue;
        if (children.isNotEmpty) children.add(const SizedBox(width: 2));
        children.add(
          Expanded(
            flex: values[i],
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: shades[i],
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        );
      }
    }
    final semantics = Semantics(
      label: [
        for (var i = 0; i < levels.length; i++)
          '${levels[i].label} ${values[i]} 道',
      ].join('，'),
      child: ExcludeSemantics(
        child: SizedBox(
          height: height,
          child: Row(children: children),
        ),
      ),
    );
    if (!showLabels) return semantics;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        semantics,
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < levels.length; i++)
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${values[i]}',
                      style: theme.text.titleMedium.copyWith(
                        fontSize: 17,
                        fontFeatures: theme.text.figures.fontFeatures,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      levels[i].label,
                      style: theme.text.labelSmall.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}

import 'dart:async';
import 'dart:math' as math;

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/user_failure.dart';
import '../../domain/models/question.dart' show QuestionMastery;
import '../../domain/models/study.dart';
import '../../domain/rules/time_policy.dart';
import '../design/theme.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_ticks.dart';
import '../design/zhixin_toast.dart';
import '../shared/workspace_widgets.dart';

/// 学习统计页：今日与本周累计、本周七天时间条、今日分模式与做题、
/// 题目掌握度分布，以及可撤销的手动补录。
///
/// 七日数据只读一次：从本周一零点取到今日归属日结束，再按
/// `attributionDayRange` 与 `overlapSeconds` 分到周一至周日七个归属日，
/// 与 `StudyLogService.summaryForDay` 同一种算法。今日累计、分模式时长与
/// 本周累计都从这七桶里取，三个数字与七条时间条互相对得上。
class StudyStatsPage extends StatefulWidget {
  const StudyStatsPage({super.key});

  @override
  State<StudyStatsPage> createState() => _StudyStatsPageState();
}

class _StudyStatsPageState extends State<StudyStatsPage> {
  final TextEditingController _minutes = TextEditingController();
  bool _started = false;
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _undoReceiptId;
  int _todaySeconds = 0;
  int _focusSeconds = 0;
  int _activeSeconds = 0;
  int _manualSeconds = 0;
  int _weekSeconds = 0;
  Map<QuestionMastery, int> _mastery = const {};
  int _answeredToday = 0;
  int _correctToday = 0;
  List<_StudyDay> _days = const [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_load());
  }

  @override
  void dispose() {
    _minutes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final scope = AppScope.of(context);
    try {
      final now = scope.clock();
      final policy = scope.timePolicy;
      final todayRange = policy.attributionDayRange(now);
      // 归属周按今日归属日所在的自然周取周一到周日；每日截止小时之前的凌晨
      // 仍属于前一天，所以周一凌晨打开时看到的是上一个归属周，而不是空的本周。
      final todayDate = policy.attributionDate(now);
      final weekStart = policy.naturalWeekStart(todayDate);
      final logs = await scope.study.studyLogs.studyLogs.inRange(
        from: weekStart,
        to: todayRange.endExclusive,
      );
      final days = _bucketWeek(
        policy: policy,
        weekStart: weekStart,
        todayDate: todayDate,
        logs: logs,
      );
      final today = days.firstWhere((day) => day.isToday);
      final questions = await scope.chat.learning.listQuestions();
      final learning = scope.chat.learning;
      final attempts = await learning.attempts.submittedBetween(
        todayRange.start,
        todayRange.endExclusive,
      );
      final counts = <QuestionMastery, int>{};
      for (final question in questions) {
        counts[question.mastery] = (counts[question.mastery] ?? 0) + 1;
      }
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = null;
        _days = days;
        _todaySeconds = today.totalSeconds;
        _focusSeconds = today.focusSeconds;
        _activeSeconds = today.activeSeconds;
        _manualSeconds = today.manualSeconds;
        _weekSeconds = days.fold<int>(0, (sum, day) => sum + day.totalSeconds);
        _mastery = counts;
        _answeredToday = attempts.length;
        _correctToday = attempts.where((it) => it.isCorrect == true).length;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '统计暂时读不出来，可以再试一次';
      });
    }
  }

  /// 把一次取回的记录按归属日分到周一至周日七桶；每一桶的秒数口径与
  /// `StudyLogService.summaryForDay` 相同：只取落在该归属日区间里的交集秒数，
  /// 一条跨过截止小时的记录分别落进相邻两天，不重复计算。
  static List<_StudyDay> _bucketWeek({
    required TimePolicy policy,
    required DateTime weekStart,
    required DateTime todayDate,
    required List<StudyLog> logs,
  }) {
    final todayIndex = todayDate.weekday - 1;
    final days = <_StudyDay>[];
    for (var index = 0; index < 7; index++) {
      final date = DateTime(
        weekStart.year,
        weekStart.month,
        weekStart.day + index,
      );
      // 取当日中午计算归属日区间：凌晨零点会落到前一天，中午一定落在当天。
      final range = policy.attributionDayRange(
        DateTime(date.year, date.month, date.day, 12),
      );
      var focus = 0;
      var active = 0;
      var manual = 0;
      final entries = <_DayLog>[];
      for (final log in logs) {
        final seconds = policy.overlapSeconds(
          startedAt: log.startedAt,
          endedAt: log.endedAt,
          durationSeconds: log.durationSeconds,
          rangeStart: range.start,
          rangeEndExclusive: range.endExclusive,
        );
        if (seconds <= 0) continue;
        switch (log.mode) {
          case StudyLogMode.focus:
            focus += seconds;
          case StudyLogMode.active:
            active += seconds;
          case StudyLogMode.manual:
            manual += seconds;
          case StudyLogMode.unknown:
            active += seconds;
        }
        entries.add(_DayLog(log: log, seconds: seconds));
      }
      days.add(
        _StudyDay(
          date: date,
          start: range.start,
          endExclusive: range.endExclusive,
          entries: entries,
          focusSeconds: focus,
          activeSeconds: active,
          manualSeconds: manual,
          isToday: index == todayIndex,
          isFuture: index > todayIndex,
        ),
      );
    }
    return days;
  }

  Future<void> _submit() async {
    final minutes = int.tryParse(_minutes.text.trim());
    if (minutes == null || minutes < 1) {
      showToast(context, '补录时长写 1 到 720 的整数分钟');
      return;
    }
    if (minutes > 720) {
      showToast(context, '一次最多 12 小时，更长的时间请分成几笔');
      return;
    }
    final scope = AppScope.of(context);
    setState(() => _saving = true);
    try {
      final now = scope.clock();
      final result = await scope.study.studyLogs.addManualLog(
        startedAt: now.subtract(Duration(minutes: minutes)),
        durationMinutes: minutes,
        note: '手动补录',
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _undoReceiptId = result.receiptId;
        _minutes.clear();
      });
      showToast(context, '已补录 $minutes 分钟');
      await _load();
    } on UserFailure catch (failure) {
      if (!mounted) return;
      setState(() => _saving = false);
      showToast(context, failure.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      showToast(context, '补录没有写进本机，可以再试一次');
    }
  }

  Future<void> _undo() async {
    final receiptId = _undoReceiptId;
    if (receiptId == null) return;
    final scope = AppScope.of(context);
    try {
      await scope.data.undo.undoReceipt(receiptId);
      if (!mounted) return;
      setState(() => _undoReceiptId = null);
      showToast(context, '已撤销这笔补录');
      await _load();
    } catch (_) {
      if (!mounted) return;
      showToast(context, '撤销没有完成，可以再试一次');
    }
  }

  Future<void> _retry() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    await _load();
  }

  static String _duration(int seconds) {
    if (seconds <= 0) return '还没有记录';
    final minutes = (seconds / 60).ceil();
    if (minutes < 60) return '$minutes 分钟';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return rest == 0 ? '$hours 小时' : '$hours 小时 $rest 分钟';
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final masteryTotal = _mastery.values.fold<int>(
      0,
      (sum, count) => sum + count,
    );
    return DetailScaffold(
      header: const ZhixinHeader(title: Text('学习统计'), showBack: true),
      child: Builder(
        builder: (context) => ListView(
          padding: theme.space.scrollInsets(context, top: theme.space.lg),
          children: [
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: PageLoading(),
              ),
            if (!_loading && _error != null) ...[
              SectionHeading(title: '学习统计', subtitle: _error!, first: true),
              GroupCard(
                children: [
                  GroupRow(title: '重新读取', onPress: () => unawaited(_retry())),
                ],
              ),
            ],
            if (!_loading && _error == null) ...[
              const SectionHeading(title: '累计时长', first: true),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _Stat(
                      key: const ValueKey('stats-today-total'),
                      label: '今日累计',
                      value: _duration(_todaySeconds),
                    ),
                  ),
                  SizedBox(width: theme.space.md),
                  Expanded(
                    child: _Stat(
                      key: const ValueKey('stats-week-total'),
                      label: '本周累计',
                      value: _duration(_weekSeconds),
                    ),
                  ),
                ],
              ),
              const SectionHeading(
                title: '本周七天',
                subtitle: '从周一到周日按每日截止小时归属；补录画在当日末端，未来几天留空。',
              ),
              _WeekStrip(days: _days),
              const SectionHeading(title: '今日分模式'),
              _MetricGroup(
                rows: [
                  _MetricRow(
                    key: const ValueKey('stats-mode-focus'),
                    label: '专注计时',
                    value: _duration(_focusSeconds),
                  ),
                  _MetricRow(
                    key: const ValueKey('stats-mode-active'),
                    label: '活跃学习',
                    value: _duration(_activeSeconds),
                  ),
                  _MetricRow(
                    key: const ValueKey('stats-mode-manual'),
                    label: '手动补录',
                    value: _duration(_manualSeconds),
                  ),
                ],
              ),
              const SectionHeading(title: '今日做题'),
              _MetricGroup(
                rows: [
                  _MetricRow(
                    key: const ValueKey('stats-answered'),
                    label: '已提交',
                    value: _answeredToday == 0 ? '还没有提交' : '$_answeredToday 道',
                  ),
                  _MetricRow(
                    key: const ValueKey('stats-accuracy'),
                    label: '正确率',
                    value: _answeredToday == 0
                        ? '还没有提交'
                        : '${(_correctToday * 100 / _answeredToday).round()}%',
                  ),
                ],
              ),
              SectionHeading(
                title: '题目掌握度',
                subtitle: masteryTotal == 0
                    ? '还没有题目，整理进题库后会在这里按四档分布。'
                    : '共 $masteryTotal 道题，按四档掌握程度分布。',
              ),
              ZhixinMasteryDistribution(
                key: const ValueKey('stats-mastery'),
                counts: _mastery,
              ),
              const SectionHeading(
                title: '手动补录',
                subtitle: '离线纸质学习结束后记一笔，时长按每日截止小时计入归属日。',
              ),
              forui.FCard(
                child: Padding(
                  padding: EdgeInsets.all(theme.space.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      forui.FTextField(
                        key: const ValueKey('stats-manual-input'),
                        control: .managed(controller: _minutes),
                        enabled: !_saving,
                        keyboardType: TextInputType.number,
                        label: const Text('时长（分钟）'),
                        description: const Text('每次 1 至 720 的整数分钟；补录会生成可撤销回执。'),
                      ),
                      SizedBox(height: theme.space.sm),
                      forui.FButton(
                        key: const ValueKey('stats-manual-submit'),
                        onPress: _saving ? null : () => unawaited(_submit()),
                        child: Text(_saving ? '正在补录…' : '补录'),
                      ),
                      if (_undoReceiptId != null) ...[
                        SizedBox(height: theme.space.md),
                        forui.FButton(
                          key: const ValueKey('stats-manual-undo'),
                          variant: forui.FButtonVariant.outline,
                          onPress: () => unawaited(_undo()),
                          child: const Text('撤销这笔补录'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              SizedBox(height: theme.space.xl),
            ],
          ],
        ),
      ),
    );
  }
}

/// 一个归属日的分模式秒数与参与画的记录。
///
/// [entries] 里的每条记录都带落在这一天的交集秒数：跨过截止小时的补录会按
/// 两天的交集拆成两段，时间条上的斜线宽度与当日分钟数用同一份秒数。
class _StudyDay {
  const _StudyDay({
    required this.date,
    required this.start,
    required this.endExclusive,
    required this.entries,
    required this.focusSeconds,
    required this.activeSeconds,
    required this.manualSeconds,
    required this.isToday,
    required this.isFuture,
  });

  final DateTime date;

  /// 该归属日区间的起止：[归属日 cutoffHour 点, 次日 cutoffHour 点)。
  final DateTime start;
  final DateTime endExclusive;
  final List<_DayLog> entries;
  final int focusSeconds;
  final int activeSeconds;
  final int manualSeconds;
  final bool isToday;
  final bool isFuture;

  int get totalSeconds => focusSeconds + activeSeconds + manualSeconds;
}

class _DayLog {
  const _DayLog({required this.log, required this.seconds});

  final StudyLog log;

  /// 落在这一天的交集秒数。
  final int seconds;
}

/// 一组上下排列的指标行，行间用发丝线分开，不套卡片外框。
class _MetricGroup extends StatelessWidget {
  const _MetricGroup({required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < rows.length; index++) ...[
          if (index > 0) HairlineDivider(color: theme.colors.outlineVariant),
          rows[index],
        ],
      ],
    );
  }
}

/// 一行「名称在左、数字在右」的指标：正文 16 sp，数字用等宽数字。
class _MetricRow extends StatelessWidget {
  const _MetricRow({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: theme.space.md),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.text.bodyLarge.copyWith(
                color: theme.colors.onSurface,
              ),
            ),
          ),
          SizedBox(width: theme.space.md),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                value,
                maxLines: 1,
                style: theme.text.figures.copyWith(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: theme.colors.onSurface,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一个累计数字：上面一行 13 sp 说明，下面一行 28 sp 细体等宽数字。
class _Stat extends StatelessWidget {
  const _Stat({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: theme.text.labelMedium.copyWith(
            fontSize: 13,
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        SizedBox(height: theme.space.xs),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            style: theme.text.figures.copyWith(
              fontSize: 28,
              fontWeight: FontWeight.w300,
              height: 1.2,
              color: theme.colors.onSurface,
            ),
          ),
        ),
      ],
    );
  }
}

/// 本周七天：周一至周日逐日一行，左侧星期与日期，右侧当日分钟数，下面是
/// 当日时间条。七天用同一条完整归属日做横轴，长度一致，便于比较哪一天多；
/// 今天用主色浅底、主色文字与“今天”标记突出；未来几天只留空条与“—”。
class _WeekStrip extends StatelessWidget {
  const _WeekStrip({required this.days});

  final List<_StudyDay> days;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return forui.FCard(
      key: const ValueKey('stats-week'),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.sm,
          vertical: theme.space.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var index = 0; index < days.length; index++) ...[
              if (index > 0)
                HairlineDivider(
                  indent: theme.space.sm,
                  endIndent: theme.space.sm,
                  color: theme.colors.outlineVariant,
                ),
              _WeekDayRow(
                key: ValueKey('stats-week-day-$index'),
                day: days[index],
                index: index,
              ),
            ],
            SizedBox(height: theme.space.md),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: theme.space.sm),
              child: const _WeekLegend(),
            ),
          ],
        ),
      ),
    );
  }
}

class _WeekDayRow extends StatelessWidget {
  const _WeekDayRow({super.key, required this.day, required this.index});

  final _StudyDay day;
  final int index;

  static const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final today = day.isToday;
    final weekday = _weekdays[index];
    final date = '${day.date.month}/${day.date.day}';
    final minutes = day.isFuture ? '—' : _minutesText(day.totalSeconds);
    final foreground = day.isFuture
        ? theme.colors.onSurfaceVariant.withValues(alpha: 0.7)
        : (today ? theme.colors.primary : theme.colors.onSurface);
    return Container(
      decoration: BoxDecoration(
        color: today ? theme.colors.primarySoft : null,
        borderRadius: BorderRadius.circular(theme.radius.control.topLeft.x),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: theme.space.sm,
        vertical: theme.space.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: theme.space.sm,
            runSpacing: theme.space.xs,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    weekday,
                    style: theme.text.labelLarge.copyWith(
                      color: foreground,
                      fontWeight: today ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  SizedBox(width: theme.space.xs + 2),
                  Text(
                    date,
                    style: theme.text.figures.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w400,
                      color: today
                          ? theme.colors.primary
                          : theme.colors.onSurfaceVariant,
                    ),
                  ),
                  if (today) ...[
                    SizedBox(width: theme.space.xs + 2),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colors.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '今天',
                        style: theme.text.labelSmall.copyWith(
                          fontSize: 11,
                          height: 1.3,
                          fontWeight: FontWeight.w600,
                          color: theme.colors.primary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              Text(
                minutes,
                style: theme.text.figures.copyWith(
                  fontSize: 13,
                  fontWeight: today ? FontWeight.w600 : FontWeight.w500,
                  color: foreground,
                ),
              ),
            ],
          ),
          SizedBox(height: theme.space.sm),
          _WeekTimeBar(day: day, barKey: ValueKey('stats-week-bar-$index')),
        ],
      ),
    );
  }

  static String _minutesText(int seconds) {
    if (seconds <= 0) return '0 分钟';
    final minutes = (seconds / 60).ceil();
    if (minutes < 60) return '$minutes 分钟';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return rest == 0 ? '$hours 小时' : '$hours 小时 $rest 分钟';
  }
}

/// 七日视图里的一天时间条：与今天页的时间条同一套画法。
///
/// 横轴固定为完整归属日（每日截止时刻到次日截止时刻），七天同宽。阅读与讨论
/// 用主色半透明，专注用主色实色；补录没有真实时刻，从右端向左排在当日末端，
/// 用斜线底纹区分。横轴不截到此刻，这样今天与前几天可以直接比较。
class _WeekTimeBar extends StatelessWidget {
  const _WeekTimeBar({required this.day, this.barKey});

  final _StudyDay day;
  final Key? barKey;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final active = theme.colors.primary.withValues(alpha: 0.55);
    final focus = theme.colors.primary;
    final spanSeconds = math.max(
      day.endExclusive.difference(day.start).inSeconds,
      60,
    );
    final track = theme.colors.surfaceContainerHigh;
    final manual = day.entries
        .where((entry) => entry.log.mode == StudyLogMode.manual)
        .toList(growable: false);
    return Semantics(
      key: barKey,
      container: true,
      label: _label(),
      child: ExcludeSemantics(
        child: SizedBox(
          height: 10,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final children = <Widget>[];
              for (final entry in day.entries) {
                if (entry.log.mode == StudyLogMode.manual) continue;
                final start = _clamp(
                  entry.log.startedAt,
                  day.start,
                  day.endExclusive,
                );
                final end = _clamp(
                  entry.log.endedAt,
                  day.start,
                  day.endExclusive,
                );
                final left =
                    start.difference(day.start).inSeconds / spanSeconds;
                var right = end.difference(day.start).inSeconds / spanSeconds;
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
                        color: entry.log.mode == StudyLogMode.focus
                            ? focus
                            : active,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                );
              }
              // 补录从当日末端向左排；斜线宽度按落在这一天的交集秒数取，
              // 与右侧显示的当日分钟数同口径。
              var cursor = 1.0;
              for (final entry in manual) {
                final segment = (entry.seconds / spanSeconds).clamp(0.01, 0.5);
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
                        painter: _WeekHatchPainter(color: active),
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
                        color: track,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  ...children,
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  String _label() {
    final weekday = const [
      '周一',
      '周二',
      '周三',
      '周四',
      '周五',
      '周六',
      '周日',
    ][day.date.weekday - 1];
    final date = '${day.date.month}月${day.date.day}日';
    if (day.isFuture) return '$weekday $date 未来日期，暂无学习记录';
    final parts = <String>[];
    if (day.focusSeconds > 0) {
      parts.add('专注 ${_WeekDayRow._minutesText(day.focusSeconds)}');
    }
    if (day.activeSeconds > 0) {
      parts.add('活跃 ${_WeekDayRow._minutesText(day.activeSeconds)}');
    }
    if (day.manualSeconds > 0) {
      parts.add('补录 ${_WeekDayRow._minutesText(day.manualSeconds)}');
    }
    if (parts.isEmpty) return '$weekday $date 暂无学习记录';
    return '$weekday $date 学习 ${_WeekDayRow._minutesText(day.totalSeconds)}：${parts.join('，')}';
  }
}

class _WeekHatchPainter extends CustomPainter {
  _WeekHatchPainter({required this.color});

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
  bool shouldRepaint(covariant _WeekHatchPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// 七日时间条的图例：与今天页同一套颜色与说法，三种标记始终列出。
class _WeekLegend extends StatelessWidget {
  const _WeekLegend();

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final active = theme.colors.primary.withValues(alpha: 0.55);
    final focus = theme.colors.primary;
    return Wrap(
      spacing: 14,
      runSpacing: 6,
      children: [
        _LegendItem(color: active, label: '阅读与讨论'),
        _LegendItem(color: focus, label: '专注'),
        _LegendItem(
          painter: _WeekHatchPainter(color: active),
          label: '补录（不计时刻）',
        ),
      ],
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({this.color, this.painter, required this.label});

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
            fontSize: 13,
            color: theme.colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 把时刻夹到一天的范围里；时间条只画落在该归属日区间内的部分。
DateTime _clamp(DateTime value, DateTime start, DateTime end) {
  if (value.isBefore(start)) return start;
  if (value.isAfter(end)) return end;
  return value;
}

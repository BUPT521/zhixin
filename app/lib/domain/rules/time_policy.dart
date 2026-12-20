/// 取当前时刻的函数；测试里换成固定时钟（01 第 3.2 节）。
typedef Clock = DateTime Function();

DateTime systemClock() => DateTime.now();

/// 自然日：当天零点。页面与规则原先各写一次 DateTime(y, m, d)，统一从这里取。
DateTime naturalDay(DateTime at) => DateTime(at.year, at.month, at.day);

/// 时间口径：真实发生时刻、自然日期与自然周。
///
/// 1.0.0 取消每日截止小时（ADR-0154），事项截止、记录分组与备份文件名一律按
/// 设备本地自然日从零点起算，页面与仓库不再各自拼日期。
class TimePolicy {
  TimePolicy({required this.clock});

  final Clock clock;

  /// 真实发生时刻。
  DateTime get now => clock();

  /// 事项截止与记录分组采用的自然日期（当天零点）。
  ///
  /// 数据库里的时刻读出来是 UTC，先换回设备本地时区再取年月日，否则临近零点的
  /// 记录会按 UTC 日期归到前一天。
  DateTime naturalDate(DateTime at) => naturalDay(at.toLocal());

  /// 自然日覆盖的真实区间：[当天零点, 次日零点)。
  ({DateTime start, DateTime endExclusive}) naturalDayRange(DateTime at) {
    final day = naturalDate(at);
    return (
      start: day,
      endExclusive: DateTime(day.year, day.month, day.day + 1),
    );
  }

  /// 自然周的起点（周一零点）。
  DateTime naturalWeekStart(DateTime at) {
    final day = naturalDate(at);
    return DateTime(day.year, day.month, day.day - (day.weekday - 1));
  }

  /// 自然周覆盖的真实区间：[周一零点, 下周一零点)。
  ({DateTime start, DateTime endExclusive}) naturalWeekRange(DateTime at) {
    final monday = naturalWeekStart(at);
    return (
      start: monday,
      endExclusive: DateTime(monday.year, monday.month, monday.day + 7),
    );
  }

  /// 一段学习记录落在区间内的秒数：按时间交集裁剪，且不超过记录自身时长。
  ///
  /// 跨过自然日边界的 `active`、`focus` 与 `manual` 记录因此只计入自然日落在
  /// 区间内的部分，不会被两天各算一次。
  int overlapSeconds({
    required DateTime startedAt,
    required DateTime endedAt,
    required int durationSeconds,
    required DateTime rangeStart,
    required DateTime rangeEndExclusive,
  }) {
    final start = startedAt.isAfter(rangeStart) ? startedAt : rangeStart;
    final end = endedAt.isBefore(rangeEndExclusive)
        ? endedAt
        : rangeEndExclusive;
    final seconds = end.difference(start).inSeconds;
    if (seconds <= 0) return 0;
    return seconds > durationSeconds ? durationSeconds : seconds;
  }
}

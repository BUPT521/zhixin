import 'day_key.dart';

/// 取当前时刻的函数；测试里换成固定时钟（01 第 3.2 节）。
typedef Clock = DateTime Function();

DateTime systemClock() => DateTime.now();

/// 01 的 `app_meta` 里 `day_cutoff_hour` 的默认值；没有读到配置时用它。
const int defaultDayCutoffHour = 4;

/// 自然日：当天零点。页面与规则原先各写一次 DateTime(y, m, d)，统一从这里取。
DateTime naturalDay(DateTime at) => DateTime(at.year, at.month, at.day);

/// 时间口径：真实发生时刻、自然日期与学习记录的归属日。
///
/// 事项的截止日期按自然日期筛选，学习记录按
/// [cutoffHour] 归到前一天或当天，只影响记录的展示与分组。两种口径分开计算，
/// 页面与仓库不再各自拼日期。
class TimePolicy {
  TimePolicy({required this.clock, this.cutoffHour = 4}) {
    requireDayCutoffHour(cutoffHour);
  }

  final Clock clock;
  final int cutoffHour;

  /// 真实发生时刻。
  DateTime get now => clock();

  /// 事项截止日期采用的自然日期（当天零点）。
  DateTime naturalDate(DateTime at) => naturalDay(at);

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

  /// 学习记录的归属日，返回 `YYYY-MM-DD`；只用于记录展示与分组。
  String attributionDay(DateTime at) => dayKey(at, cutoffHour: cutoffHour);

  /// 学习记录归属日的当天零点：记录页按它分组，凌晨的记录按截止小时算到前一天。
  DateTime attributionDate(DateTime at) =>
      naturalDay(DateTime.parse(attributionDay(at)));

  /// 学习记录归属日覆盖的真实区间：[归属日 cutoffHour 点, 次日 cutoffHour 点)。
  ///
  /// 与 [naturalDayRange] 分开：事项截止仍按自然日，学习时长的统计、首页
  /// 今日累计与周汇总按每日截止小时归属（01 第 3.2 节）。
  ({DateTime start, DateTime endExclusive}) attributionDayRange(DateTime at) {
    final day = attributionDate(at);
    return (
      start: DateTime(day.year, day.month, day.day, cutoffHour),
      endExclusive: DateTime(day.year, day.month, day.day + 1, cutoffHour),
    );
  }

  /// 一段学习记录落在区间内的秒数：按时间交集裁剪，且不超过记录自身时长。
  ///
  /// 跨过截止小时或自然日的 `active`、`focus` 与 `manual` 记录因此只计入
  /// 归属日落在区间内的部分，不会被两天各算一次。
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

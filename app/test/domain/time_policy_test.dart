import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/time_condition.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

void main() {
  TimePolicy policyAt(DateTime at) => TimePolicy(clock: () => at);

  test('自然日区间从当天零点到次日零点', () {
    final at = DateTime(2026, 11, 7, 0, 56);
    final policy = policyAt(at);

    expect(policy.naturalDate(at), DateTime(2026, 11, 7));
    final range = policy.naturalDayRange(at);
    expect(range.start, DateTime(2026, 11, 7));
    expect(range.endExclusive, DateTime(2026, 11, 8));

    final monthEnd = DateTime(2026, 11, 30, 23, 59);
    expect(
      policyAt(monthEnd).naturalDayRange(monthEnd).endExclusive,
      DateTime(2026, 12, 1),
    );
  });

  test('凌晨时刻仍算当天，跨过零点才换天', () {
    // 1.0.0 取消每日截止小时（ADR-0154），原来的凌晨 4 点切日不再生效。
    final earlyMorning = DateTime(2026, 11, 7, 3, 30);
    final policy = policyAt(earlyMorning);
    expect(policy.naturalDate(earlyMorning), DateTime(2026, 11, 7));
    final range = policy.naturalDayRange(earlyMorning);
    expect(range.start, DateTime(2026, 11, 7));
    expect(range.endExclusive, DateTime(2026, 11, 8));

    final beforeMidnight = DateTime(2026, 11, 6, 23, 59);
    final afterMidnight = DateTime(2026, 11, 7, 0, 1);
    expect(policy.naturalDate(beforeMidnight), DateTime(2026, 11, 6));
    expect(policy.naturalDate(afterMidnight), DateTime(2026, 11, 7));
    expect(
      policy
          .naturalDate(afterMidnight)
          .difference(policy.naturalDate(beforeMidnight))
          .inDays,
      1,
    );
  });

  test('数据库里的 UTC 时刻按设备本地时区取自然日', () {
    final utc = DateTime.utc(2026, 11, 15, 16, 30);
    final local = utc.toLocal();
    final policy = policyAt(local);

    expect(
      policy.naturalDate(utc),
      DateTime(local.year, local.month, local.day),
    );
  });

  test('自然周从周一零点起算，跨月也取同一周区间', () {
    final monday = DateTime(2026, 11, 9, 0, 56);
    final policy = policyAt(monday);
    expect(policy.naturalWeekStart(monday), DateTime(2026, 11, 9));
    final week = policy.naturalWeekRange(monday);
    expect(week.start, DateTime(2026, 11, 9));
    expect(week.endExclusive, DateTime(2026, 11, 16));

    final crossMonth = DateTime(2026, 12, 2, 15);
    expect(
      policyAt(crossMonth).naturalWeekRange(crossMonth).start,
      DateTime(2026, 11, 30),
    );
  });

  test('TimeCondition.parse 将 UTC 当前时刻换成本地自然日计算边界', () {
    final utc = DateTime.utc(2026, 11, 15, 20, 30);
    final local = utc.toLocal();
    final expectedStart = DateTime(local.year, local.month, local.day);
    final parsed = TimeCondition.parse('今天做了什么', utc)!;
    expect(parsed.from, expectedStart);
    expect(parsed.to, DateTime(local.year, local.month, local.day + 1));
  });

  test('回查作答时，指定日期与相对日期都覆盖完整本地自然日', () {
    // 包含欧美夏令时切换日与跨年边界，按测试设备实际时区验证。
    for (final start in [
      DateTime(2026, 3, 8),
      DateTime(2026, 3, 29),
      DateTime(2026, 10, 25),
      DateTime(2026, 11, 1),
      DateTime(2026, 12, 31),
    ]) {
      final end = DateTime(start.year, start.month, start.day + 1);
      final monthDay = '${start.month}月${start.day}日';
      for (final (query, offset) in [
        ('${start.year}年$monthDay', 1),
        (monthDay, 0),
        ('今天', 0),
        ('昨天', 1),
        ('前天', 2),
      ]) {
        final now = DateTime(start.year, start.month, start.day + offset, 12);
        final range = TimeCondition.parse('$query 的作答', now.toUtc())!;
        expect(range.from, start, reason: query);
        expect(range.to, end, reason: query);
        expect(
          range.contains(end.subtract(const Duration(milliseconds: 1))),
          isTrue,
        );
        expect(range.contains(end), isFalse);
      }
    }
  });
}

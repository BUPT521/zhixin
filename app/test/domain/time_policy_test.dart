import 'package:flutter_test/flutter_test.dart';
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
}

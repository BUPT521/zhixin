import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/plan_due.dart';

void main() {
  test('截止当天整天算按时，次日零点起才算逾期', () {
    final due = DateTime(2026, 12, 10);

    expect(planItemOverdue(due, DateTime(2026, 12, 9, 23, 59)), isFalse);
    expect(planItemOverdue(due, DateTime(2026, 12, 10, 0, 1)), isFalse);
    expect(planItemOverdue(due, DateTime(2026, 12, 10, 23, 59)), isFalse);
    expect(planItemOverdue(due, DateTime(2026, 12, 11)), isTrue);
  });

  test('没有截止日期的事项不算逾期', () {
    expect(planItemOverdue(null, DateTime(2026, 12, 11)), isFalse);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/mastery_rules.dart';
import 'package:zhixin/domain/rules/time_format.dart';

void main() {
  test('SM-2 区分对错与应用内的提示记录，未判定不影响易度', () {
    const initial = Sm2State();
    final once = initial.record(true, false);
    final twice = once.record(true, false);
    expect(initial.interval(0), 1);
    expect(once.interval(1), 6);
    expect(twice.interval(6), 17);
    expect(
      initial
          .record(false, false)
          .record(true, false)
          .record(true, false)
          .interval(6),
      13,
    );
    expect(twice.record(true, true).interval(6), 1);
    expect(twice.record(null, true), same(twice));
    expect(
      initial
          .record(false, false)
          .record(false, false)
          .record(false, false)
          .ease,
      130,
    );
  });

  test('UTC 毫秒 ISO-8601 格式化与解析保持字典序一致', () {
    final utc = DateTime.utc(2026, 12, 15, 22, 5, 9, 42);
    expect(formatDateTime(utc), '2026-12-15T22:05:09.042Z');
    expect(requiredDateTime('2026-12-15T22:05:09.042Z'), utc);
  });

  test('改判、提示和连续答对只影响复习建议，不替用户选择掌握度', () {
    final now = DateTime.utc(2026, 12, 15, 10);
    final due = now.subtract(const Duration(days: 2));
    for (final level in QuestionMastery.values) {
      for (final (verdict, hint, days) in const [
        (true, false, 48),
        (true, true, 3),
        (false, false, 1),
        (false, true, 1),
        (null, false, 17),
        (null, true, 17),
      ]) {
        final result = nextMasteryTransition(
          currentMastery: level,
          currentIntervalDays: 17,
          currentNextReviewAt: due,
          memory: const Sm2State(successes: 3, ease: 280),
          isCorrect: verdict,
          usedHint: hint,
          now: now,
        );
        expect(result.mastery, level);
        if (level == QuestionMastery.mastered) {
          expect(result.intervalDays, 17);
          expect(result.nextReviewAt, isNull);
        } else {
          expect(result.intervalDays, days);
          expect(
            result.nextReviewAt,
            verdict == null ? due : now.add(Duration(days: days)),
          );
        }
      }
    }
  });

  test('清除掌握度保留已有复习时间，没有复习时间时也不主动添加', () {
    final now = DateTime.utc(2026, 12, 15, 10);
    for (final due in [null, now.add(const Duration(days: 2))]) {
      final result = manualMasteryOverride(
        targetMastery: QuestionMastery.unrated,
        currentIntervalDays: 6,
        currentNextReviewAt: due,
        now: now,
      );
      expect(result.mastery, QuestionMastery.unrated);
      expect(result.intervalDays, 6);
      expect(result.nextReviewAt, due);
    }
  });

  test('手动覆盖掌握度：标定已掌握清空到期时间，其余档位给出至少一天间隔', () {
    final now = DateTime.utc(2026, 12, 15, 10);

    final mastered = manualMasteryOverride(
      targetMastery: QuestionMastery.mastered,
      currentIntervalDays: 6,
      now: now,
    );
    expect(mastered.mastery, QuestionMastery.mastered);
    expect(mastered.nextReviewAt, isNull);

    final vague = manualMasteryOverride(
      targetMastery: QuestionMastery.vague,
      currentIntervalDays: 6,
      now: now,
    );
    expect(vague.mastery, QuestionMastery.vague);
    expect(vague.intervalDays, 1);
    expect(vague.nextReviewAt, now.add(const Duration(days: 1)));
  });
}

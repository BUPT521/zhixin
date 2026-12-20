import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/mastery_rules.dart';
import 'package:zhixin/domain/rules/time_format.dart';

void main() {
  test('SM-2 按答错、借助提示答对与独立答对三档评分，未判定不影响易度', () {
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

  test('间隔重复与掌握度跃迁：mastered 强制清空 nextReviewAt，提示归入模糊', () {
    final now = DateTime.utc(2026, 12, 15, 10);

    // 独立答对（初始 -> basic, 1天）
    final step1 = nextMasteryTransition(
      currentMastery: QuestionMastery.unmastered,
      currentIntervalDays: 0,
      currentReviewCount: 0,
      isCorrect: true,
      usedHint: false,
      now: now,
    );
    expect(step1.mastery, QuestionMastery.basic);
    expect(step1.intervalDays, 1);
    expect(step1.nextReviewAt, now.add(const Duration(days: 1)));

    // 复习在 interval >= 7 且 basic 时再次独立答对 -> mastered 且 nextReviewAt == null
    final stepMastered = nextMasteryTransition(
      currentMastery: QuestionMastery.basic,
      currentIntervalDays: 17,
      currentReviewCount: 3,
      memory: const Sm2State(successes: 3, ease: 280),
      isCorrect: true,
      usedHint: false,
      now: now,
    );
    expect(stepMastered.mastery, QuestionMastery.mastered);
    expect(stepMastered.nextReviewAt, isNull);

    // 借助提示答对 -> 模糊，间隔最多 3 天，不直接升到已掌握
    final hinted = nextMasteryTransition(
      currentMastery: QuestionMastery.unmastered,
      currentIntervalDays: 0,
      currentReviewCount: 0,
      isCorrect: true,
      usedHint: true,
      now: now,
    );
    expect(hinted.mastery, QuestionMastery.vague);
    expect(hinted.intervalDays, lessThanOrEqualTo(3));
    expect(hinted.nextReviewAt, isNotNull);

    // 标定答错 -> 重置 1 天，mastered 降为 vague，其余降为 unmastered
    final wrongFromMastered = nextMasteryTransition(
      currentMastery: QuestionMastery.mastered,
      currentIntervalDays: 15,
      currentReviewCount: 5,
      isCorrect: false,
      usedHint: false,
      now: now,
    );
    expect(wrongFromMastered.mastery, QuestionMastery.vague);
    expect(wrongFromMastered.intervalDays, 1);

    // 未判定对错时保留当前掌握度，不提前升级
    final undecided = nextMasteryTransition(
      currentMastery: QuestionMastery.basic,
      currentIntervalDays: 6,
      currentReviewCount: 2,
      isCorrect: null,
      usedHint: false,
      now: now,
    );
    expect(undecided.mastery, QuestionMastery.basic);
    expect(undecided.nextReviewAt, isNotNull);
  });

  test('手动覆盖掌握度：标定已掌握清空到期时间，其余档位给出至少一天间隔', () {
    final now = DateTime.utc(2026, 12, 15, 10);

    final mastered = manualMasteryOverride(
      targetMastery: QuestionMastery.mastered,
      currentIntervalDays: 6,
      currentReviewCount: 2,
      now: now,
    );
    expect(mastered.mastery, QuestionMastery.mastered);
    expect(mastered.nextReviewAt, isNull);
    expect(mastered.reviewCount, 2);

    final vague = manualMasteryOverride(
      targetMastery: QuestionMastery.vague,
      currentIntervalDays: 6,
      currentReviewCount: 2,
      now: now,
    );
    expect(vague.mastery, QuestionMastery.vague);
    expect(vague.intervalDays, 1);
    expect(vague.nextReviewAt, now.add(const Duration(days: 1)));

    expect(skippedNextReviewAt(now), now.add(const Duration(days: 1)));
  });
}

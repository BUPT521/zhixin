/// 题目掌握度与 SM-2 复习间隔（00 §4 R3、01 §3.1）。
library;

import 'coded_enum.dart';

/// `unrated` 表示用户没有评价，`unknown` 仅用于读回本版不认识的值。
enum QuestionMastery implements CodedEnum {
  unmastered('unmastered', '未掌握'),
  vague('vague', '模糊'),
  basic('basic', '基本掌握'),
  mastered('mastered', '已掌握'),
  unrated('unrated', '未评价'),
  unknown('', '未知');

  const QuestionMastery(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static const rated = [unmastered, vague, basic, mastered];

  static QuestionMastery fromValue(String? value) =>
      codedValueOr(QuestionMastery.values, value, unknown: unknown);

  bool get isRated => rated.contains(this);
}

/// 从已提交的作答重建 SM-2 状态，易度按百分之一存放，避免向上取整误差。
///
/// 评分区分答错、答对且有应用内提示或讲解记录、答对且无此记录。
class Sm2State {
  const Sm2State({this.successes = 0, this.ease = 250});

  final int successes;
  final int ease;

  Sm2State record(bool? correct, bool usedHint) {
    if (correct == null) return this;
    final quality = !correct
        ? 1
        : usedHint
        ? 2
        : 5;
    final gap = 5 - quality;
    final updated = ease + 10 - gap * (8 + gap * 2);
    return Sm2State(
      successes: quality < 3 ? 0 : successes + 1,
      ease: updated < 130 ? 130 : updated,
    );
  }

  int interval(int previous) => switch (successes) {
    0 => 1,
    1 => 6,
    _ => ((previous * ease + 99) ~/ 100).clamp(1, 365),
  };
}

/// 一次复习或提交结算后的掌握度与下次复习时间。
///
/// 只要 [mastery] 达到 [QuestionMastery.mastered]，[nextReviewAt] 强制为空，
/// 使题目立即退出首页“今日待复习”每日队列（ADR-0154）。复习次数不再落列也
/// 不再传递（清单 B7），调度只看掌握度、间隔与 SM-2 易度。
class MasteryTransition {
  const MasteryTransition({
    required this.mastery,
    required this.intervalDays,
    required this.nextReviewAt,
  });

  final QuestionMastery mastery;
  final int intervalDays;
  final DateTime? nextReviewAt;
}

/// 作答只影响复习建议，用户未选择新档位时保留题目原有的评价。
MasteryTransition nextMasteryTransition({
  required QuestionMastery currentMastery,
  required int currentIntervalDays,
  QuestionMastery? masteryOverride,
  required DateTime? currentNextReviewAt,
  required bool? isCorrect,
  Sm2State memory = const Sm2State(),
  required bool usedHint,
  required DateTime now,
}) {
  if (masteryOverride != null &&
      masteryOverride.isRated &&
      masteryOverride != currentMastery) {
    return manualMasteryOverride(
      targetMastery: masteryOverride,
      currentIntervalDays: currentIntervalDays,
      now: now,
    );
  }
  final mastery = masteryOverride == QuestionMastery.unrated
      ? QuestionMastery.unrated
      : currentMastery;
  if (mastery == QuestionMastery.mastered || isCorrect == null) {
    return MasteryTransition(
      mastery: mastery,
      intervalDays: currentIntervalDays,
      nextReviewAt: mastery == QuestionMastery.mastered
          ? null
          : currentNextReviewAt,
    );
  }

  final nextDays = switch (isCorrect) {
    false => 1,
    true when usedHint => memory.interval(currentIntervalDays).clamp(1, 3),
    true => memory.interval(currentIntervalDays),
  };
  return MasteryTransition(
    mastery: mastery,
    intervalDays: nextDays,
    nextReviewAt: now.toUtc().add(Duration(days: nextDays)),
  );
}

/// 手动清空评价时保留原复习建议，标记为已掌握时退出自动复习。
MasteryTransition manualMasteryOverride({
  required QuestionMastery targetMastery,
  required int currentIntervalDays,
  DateTime? currentNextReviewAt,
  required DateTime now,
}) {
  if (!targetMastery.isRated || targetMastery == QuestionMastery.mastered) {
    return MasteryTransition(
      mastery: targetMastery,
      intervalDays: currentIntervalDays,
      nextReviewAt: targetMastery.isRated ? null : currentNextReviewAt,
    );
  }
  final interval = targetMastery == QuestionMastery.basic
      ? (currentIntervalDays >= 3 ? currentIntervalDays : 3)
      : 1;
  return MasteryTransition(
    mastery: targetMastery,
    intervalDays: interval,
    nextReviewAt: now.toUtc().add(Duration(days: interval)),
  );
}

/// 题目掌握度与SM-2 自适应复习调度规则（01 §3.1、02 §2.3、ADR-0123）。
library;

import 'coded_enum.dart';

/// 题目四档掌握度（01 `question.mastery`）。
enum QuestionMastery implements CodedEnum {
  unmastered('unmastered', '未掌握'),
  vague('vague', '模糊'),
  basic('basic', '基本掌握'),
  mastered('mastered', '已掌握'),
  unknown('', '未知');

  const QuestionMastery(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static QuestionMastery fromValue(String? value) =>
      codedValueOr(QuestionMastery.values, value, unknown: unknown);
}

/// 分级提示上限与有效取值（L0 表示未使用提示，L1–L5 为渐进提示层级）。
const int minHintLevel = 0;
const int maxHintLevelLimit = 5;

/// 从已提交的作答重建 SM-2 状态，易度按百分之一存放，避免向上取整误差。
class Sm2State {
  const Sm2State({this.successes = 0, this.ease = 250});

  final int successes;
  final int ease;

  Sm2State record(bool? correct, int hints) {
    if (correct == null) return this;
    final quality = !correct
        ? 1
        : hints >= 3
        ? 2
        : hints > 0
        ? 3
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
/// 使题目立即退出首页“今日待复习”每日队列（ADR-0123 决定第 2 条）。
class MasteryTransition {
  const MasteryTransition({
    required this.mastery,
    required this.intervalDays,
    required this.reviewCount,
    required this.nextReviewAt,
  });

  final QuestionMastery mastery;
  final int intervalDays;
  final int reviewCount;
  final DateTime? nextReviewAt;
}

/// 根据本次作答结果、有效提示层级与当前调度状态计算下一档掌握度与到期日。
MasteryTransition nextMasteryTransition({
  required QuestionMastery currentMastery,
  required int currentIntervalDays,
  required int currentReviewCount,
  required bool? isCorrect,
  Sm2State memory = const Sm2State(),
  required int maxHintLevel,
  required DateTime now,
}) {
  final utcNow = now.toUtc();
  final nextCount = currentReviewCount + 1;

  if (isCorrect == false) {
    final downgraded = currentMastery == QuestionMastery.mastered
        ? QuestionMastery.vague
        : QuestionMastery.unmastered;
    return MasteryTransition(
      mastery: downgraded,
      intervalDays: 1,
      reviewCount: nextCount,
      nextReviewAt: utcNow.add(const Duration(days: 1)),
    );
  }

  if (isCorrect == null) {
    // 尚未判定对错时至少保证未掌握题目进入次日队列，不提前升级掌握度。
    if (currentMastery == QuestionMastery.mastered) {
      return MasteryTransition(
        mastery: QuestionMastery.mastered,
        intervalDays: currentIntervalDays,
        reviewCount: nextCount,
        nextReviewAt: null,
      );
    }
    final keepDays = currentIntervalDays > 0 ? currentIntervalDays : 1;
    return MasteryTransition(
      mastery: currentMastery == QuestionMastery.unknown
          ? QuestionMastery.unmastered
          : currentMastery,
      intervalDays: keepDays,
      reviewCount: nextCount,
      nextReviewAt: utcNow.add(Duration(days: keepDays)),
    );
  }

  // 答对路径：若使用过分级提示则归入模糊（或保持非已掌握），不直接升至已掌握。
  if (maxHintLevel > 0) {
    final nextDays = maxHintLevel >= 3
        ? 1
        : memory.interval(currentIntervalDays).clamp(1, 3);
    return MasteryTransition(
      mastery: QuestionMastery.vague,
      intervalDays: nextDays,
      reviewCount: nextCount,
      nextReviewAt: utcNow.add(Duration(days: nextDays)),
    );
  }

  // 至少经历一次按易度计算的长间隔后，独立复习通过才毕业。
  final nextDays = memory.interval(currentIntervalDays);
  if (currentMastery == QuestionMastery.mastered ||
      (currentMastery == QuestionMastery.basic &&
          memory.successes >= 3 &&
          currentIntervalDays >= 7)) {
    return MasteryTransition(
      mastery: QuestionMastery.mastered,
      intervalDays: nextDays,
      reviewCount: nextCount,
      nextReviewAt: null,
    );
  }

  return MasteryTransition(
    mastery: QuestionMastery.basic,
    intervalDays: nextDays,
    reviewCount: nextCount,
    nextReviewAt: utcNow.add(Duration(days: nextDays)),
  );
}

/// 用户主动覆盖掌握度时同步计算对应调度字段；标定 `mastered` 强制清空到期时间。
MasteryTransition manualMasteryOverride({
  required QuestionMastery targetMastery,
  required int currentIntervalDays,
  required int currentReviewCount,
  required DateTime now,
}) {
  final utcNow = now.toUtc();
  if (targetMastery == QuestionMastery.mastered) {
    return MasteryTransition(
      mastery: QuestionMastery.mastered,
      intervalDays: currentIntervalDays,
      reviewCount: currentReviewCount,
      nextReviewAt: null,
    );
  }
  final interval = switch (targetMastery) {
    QuestionMastery.basic => currentIntervalDays >= 3 ? currentIntervalDays : 3,
    QuestionMastery.vague ||
    QuestionMastery.unmastered ||
    QuestionMastery.unknown => 1,
    QuestionMastery.mastered => 0,
  };
  return MasteryTransition(
    mastery: targetMastery == QuestionMastery.unknown
        ? QuestionMastery.unmastered
        : targetMastery,
    intervalDays: interval,
    reviewCount: currentReviewCount,
    nextReviewAt: utcNow.add(Duration(days: interval)),
  );
}

/// 队列内手动跳过复习：顺延到次日，掌握度与原间隔天数保持不变（01 §3.1）。
DateTime skippedNextReviewAt(DateTime now) =>
    now.toUtc().add(const Duration(days: 1));

/// 仅当本次流式提示实际交付非空有效正文时，才把提示层级推进到 `max(current, delivered)`。
int advanceDeliveredHintLevel({
  required int currentMaxHintLevel,
  required int deliveredLevel,
  required String deliveredContent,
}) {
  if (deliveredContent.trim().isEmpty) return currentMaxHintLevel;
  final clamped = deliveredLevel.clamp(minHintLevel, maxHintLevelLimit);
  return clamped > currentMaxHintLevel ? clamped : currentMaxHintLevel;
}

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/mastery_rules.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

void main() {
  test('UTC 毫秒 ISO-8601 格式化与解析保持字典序一致', () {
    final utc = DateTime.utc(2026, 12, 15, 22, 5, 9, 42);
    expect(formatDateTime(utc), '2026-12-15T22:05:09.042Z');
    expect(requiredDateTime('2026-12-15T22:05:09.042Z'), utc);
  });

  test('knowledge_tag 与 question_tag UUIDv5 主键按规范键确定性防重', () {
    final normA = normalizeKnowledgeTagName('  线性代数   特征值  ');
    final normB = normalizeKnowledgeTagName('线性代数 特征值');
    expect(normA, normB);
    expect(
      knowledgeTagId(goalId: 'g1', normalizedName: normA),
      knowledgeTagId(goalId: 'g1', normalizedName: normB),
    );
    expect(
      knowledgeTagId(goalId: 'g1', normalizedName: normA),
      isNot(knowledgeTagId(goalId: null, normalizedName: normA)),
    );
  });

  test('间隔重复与掌握度跃迁：mastered 强制清空 nextReviewAt，提示交付才推进', () {
    final now = DateTime.utc(2026, 12, 15, 10);

    // 独立答对（初始 -> basic, 1天）
    final step1 = nextMasteryTransition(
      currentMastery: QuestionMastery.unmastered,
      currentIntervalDays: 0,
      currentReviewCount: 0,
      isCorrect: true,
      maxHintLevel: 0,
      now: now,
    );
    expect(step1.mastery, QuestionMastery.basic);
    expect(step1.intervalDays, 1);
    expect(step1.nextReviewAt, now.add(const Duration(days: 1)));

    // 复习在 interval >= 3 且 basic 时再次独立答对 -> mastered 且 nextReviewAt == null
    final stepMastered = nextMasteryTransition(
      currentMastery: QuestionMastery.basic,
      currentIntervalDays: 3,
      currentReviewCount: 2,
      isCorrect: true,
      maxHintLevel: 0,
      now: now,
    );
    expect(stepMastered.mastery, QuestionMastery.mastered);
    expect(stepMastered.nextReviewAt, isNull);

    // 标定答错 -> 重置 1 天，mastered 降为 vague，其余降为 unmastered
    final wrongFromMastered = nextMasteryTransition(
      currentMastery: QuestionMastery.mastered,
      currentIntervalDays: 15,
      currentReviewCount: 5,
      isCorrect: false,
      maxHintLevel: 0,
      now: now,
    );
    expect(wrongFromMastered.mastery, QuestionMastery.vague);
    expect(wrongFromMastered.intervalDays, 1);

    // 提示交付：空内容不推进，非空有效内容向前取最大值
    expect(
      advanceDeliveredHintLevel(
        currentMaxHintLevel: 1,
        deliveredLevel: 3,
        deliveredContent: '   ',
      ),
      1,
    );
    expect(
      advanceDeliveredHintLevel(
        currentMaxHintLevel: 1,
        deliveredLevel: 3,
        deliveredContent: '尝试写出贝叶斯公式分子部分。',
      ),
      3,
    );
  });
}

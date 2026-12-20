import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/features/learning_question_parts.dart';

/// 历次作答的“当时掌握度”：有完整规则可复核时逐次推导，对不上当前状态时退回统一值。
void main() {
  Attempt attempt(
    String id,
    DateTime at, {
    bool? correct,
    bool usedHint = false,
  }) => Attempt(
    id: id,
    questionId: 'question-1',
    isCorrect: correct,
    usedHint: usedHint,
    submittedAt: at,
  );

  final firstDay = DateTime.utc(2026, 12, 1, 8);
  final wrong = attempt('a1', firstDay, correct: false);
  final helped = attempt(
    'a2',
    firstDay.add(const Duration(days: 1)),
    correct: true,
    usedHint: true,
  );
  final independent = attempt(
    'a3',
    firstDay.add(const Duration(days: 2)),
    correct: true,
  );
  // 表单里的历史按时间从新到旧；规则重放先按时间从旧到新走完再对回原顺序。
  final newestFirst = [independent, helped, wrong];

  test('按规则重放历史：错题、提示后做对与独立做对依次得到当时掌握度', () {
    expect(
      deriveHistoryMasteries(
        history: newestFirst,
        masteryBefore: QuestionMastery.basic,
        intervalBefore: 1,
        reviewCountBefore: 3,
      ),
      [
        QuestionMastery.basic,
        QuestionMastery.vague,
        QuestionMastery.unmastered,
      ],
    );
  });

  test('只有一次作答且与当前状态一致时显示作答后的掌握度', () {
    expect(
      deriveHistoryMasteries(
        history: [wrong],
        masteryBefore: QuestionMastery.unmastered,
        intervalBefore: 1,
        reviewCountBefore: 1,
      ),
      [QuestionMastery.unmastered],
    );
  });

  test('手动改档或旧数据与重放结果对不上时，统一退回订正前的掌握度', () {
    expect(
      deriveHistoryMasteries(
        history: newestFirst,
        masteryBefore: QuestionMastery.mastered,
        intervalBefore: 7,
        reviewCountBefore: 3,
      ),
      [
        QuestionMastery.mastered,
        QuestionMastery.mastered,
        QuestionMastery.mastered,
      ],
    );
    // 复习次数、间隔对不上同样不逐行显示推导值。
    expect(
      deriveHistoryMasteries(
        history: newestFirst,
        masteryBefore: QuestionMastery.basic,
        intervalBefore: 15,
        reviewCountBefore: 3,
      ),
      [QuestionMastery.basic, QuestionMastery.basic, QuestionMastery.basic],
    );
  });

  test('暂不判断保持原档、用过提示后归入模糊，重放与列表顺序一致', () {
    final kept = attempt(
      'a2',
      firstDay.add(const Duration(days: 1)),
      correct: null,
    );
    expect(
      deriveHistoryMasteries(
        history: [kept, wrong],
        masteryBefore: QuestionMastery.unmastered,
        intervalBefore: 1,
        reviewCountBefore: 2,
      ),
      [QuestionMastery.unmastered, QuestionMastery.unmastered],
    );

    final hinted = attempt(
      'a2',
      firstDay.add(const Duration(days: 1)),
      correct: true,
      usedHint: true,
    );
    expect(
      deriveHistoryMasteries(
        history: [hinted, wrong],
        masteryBefore: QuestionMastery.vague,
        intervalBefore: 1,
        reviewCountBefore: 2,
      ),
      [QuestionMastery.vague, QuestionMastery.unmastered],
    );
  });

  test('没有历史作答时不产生任何行', () {
    expect(
      deriveHistoryMasteries(
        history: const [],
        masteryBefore: QuestionMastery.basic,
        intervalBefore: 7,
        reviewCountBefore: 3,
      ),
      isEmpty,
    );
  });

  test('一次作答的一句话摘要只用有误、用到提示与独立完成三种说法', () {
    expect(attemptSummary(attempt('a1', firstDay, correct: false)), '有误');
    expect(
      attemptSummary(attempt('a2', firstDay, correct: null, usedHint: true)),
      '未判定',
    );
    expect(
      attemptSummary(attempt('a3', firstDay, correct: true, usedHint: true)),
      '用到提示',
    );
    expect(attemptSummary(attempt('a4', firstDay, correct: true)), '独立完成');
  });
}

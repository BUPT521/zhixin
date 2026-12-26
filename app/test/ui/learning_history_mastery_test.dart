import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/features/learning_question_parts.dart';

void main() {
  test('历次作答按原记录展示对错与收到的帮助，不推断用户是否独立完成', () {
    for (final (verdict, summary, judgment) in const [
      (true, '答对', '答对'),
      (false, '有误', '有误'),
      (null, '未判定', '未判分'),
    ]) {
      final attempt = Attempt(
        id: 'a',
        questionId: 'q',
        isCorrect: verdict,
        submittedAt: DateTime.utc(2026, 12, 1),
      );
      expect(attemptSummary(attempt), summary);
      expect(attempt.judgmentLabel, judgment);
      final helped = attempt.copyWith(usedHint: true);
      expect(attemptSummary(helped), '$summary，有提示或讲解记录');
      expect(helped.judgmentLabel, judgment);
    }
  });

  test('历史记录只参与复习间隔计算，用户当前的判断和模型建议互不覆盖', () {
    final now = DateTime.utc(2026, 12, 1);
    final submitted = Attempt(
      id: 'a1',
      questionId: 'q',
      isCorrect: true,
      submittedAt: now,
    );
    for (final current in [QuestionMastery.unrated, QuestionMastery.vague]) {
      final form = CorrectionForm(
        attemptId: 'a2',
        answer: '',
        approach: '',
        usedHint: false,
        masteryBefore: current,
        intervalBefore: 1,
        history: [submitted],
        referenceSolution: '',
        conversationId: null,
      )..suggestedMastery = QuestionMastery.mastered;
      final kept = form.masteryPlan(
        verdict: true,
        manualOverride: null,
        now: now,
      );
      expect(kept.mastery, current);
      expect(kept.intervalDays, 6);
      final chosen = form.masteryPlan(
        verdict: true,
        manualOverride: form.suggestedMastery,
        now: now,
      );
      expect(chosen.mastery, QuestionMastery.mastered);
      expect(chosen.nextReviewAt, isNull);
      final changed = form.masteryPlan(
        verdict: false,
        manualOverride: QuestionMastery.basic,
        now: now,
      );
      expect(changed.mastery, QuestionMastery.basic);
      expect(changed.intervalDays, 3);
      expect(form.suggestedMastery, QuestionMastery.mastered);
      expect(form.masteryBefore, current);
    }
  });
}

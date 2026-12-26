import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/features/learning_question_parts.dart';

/// 题目页的值对象与纯规则：草稿、掌握度建议、订正快照与错行定位。
void main() {
  Attempt attempt(String id, DateTime? at) =>
      Attempt(id: id, questionId: 'question-1', submittedAt: at);

  CorrectionForm form({
    String answer = '第一行\n第二行\n第三行',
    String approach = '',
    List<String> images = const [],
    bool usedHint = false,
    QuestionMastery masteryBefore = QuestionMastery.unrated,
    int intervalBefore = 1,
    List<Attempt> history = const [],
    String referenceSolution = '',
  }) => CorrectionForm(
    attemptId: 'attempt-1',
    answer: answer,
    approach: approach,
    images: images,
    usedHint: usedHint,
    masteryBefore: masteryBefore,
    intervalBefore: intervalBefore,
    history: history,
    referenceSolution: referenceSolution,
    conversationId: null,
  );

  final now = DateTime.utc(2026, 12, 17, 4, 30);

  test('草稿只含空白时算空，答案、思路与图片任意一项有内容都算写过', () {
    expect(const AnswerDraft().hasContent, isFalse);
    expect(const AnswerDraft(answer: '  ', solution: '\n').hasContent, isFalse);
    expect(const AnswerDraft(answer: 'x = 1').hasContent, isTrue);
    expect(const AnswerDraft(solution: '先换元').hasContent, isTrue);
    expect(const AnswerDraft(images: ['hash-1']).hasContent, isTrue);
  });

  test('草稿从作答读回，比较时忽略首尾空白但图片按顺序逐张比较', () {
    expect(AnswerDraft.from(null), const AnswerDraft());
    final draft = AnswerDraft.from(
      attempt('attempt-1', now).copyWith(answerText: '答案正文', approach: '思路笔记'),
    );
    expect(draft.answer, '答案正文');
    expect(draft.solution, '思路笔记');
    expect(draft.images, isEmpty);

    const left = AnswerDraft(answer: ' x = 1 ', solution: '先换元');
    const right = AnswerDraft(answer: 'x = 1', solution: ' 先换元 ');
    expect(left, right);
    expect(left.hashCode, right.hashCode);
    expect(
      left,
      isNot(const AnswerDraft(answer: 'x = 1', solution: '先换元', images: ['a'])),
    );
    expect(
      const AnswerDraft(images: ['a', 'b']),
      isNot(const AnswerDraft(images: ['b', 'a'])),
    );
    expect(const AnswerDraft(images: ['a']), const AnswerDraft(images: ['a']));
  });

  test('模型结论与掌握度的界面说法', () {
    expect(verdictLabel(AttemptModelResult.correct), '正确');
    expect(verdictLabel(AttemptModelResult.partial), '部分正确');
    expect(verdictLabel(AttemptModelResult.wrong), '有误');
    expect(verdictLabel(AttemptModelResult.uncertain), '待核实');
    expect(verdictLabel(AttemptModelResult.unknown), '待核实');
    expect(QuestionMastery.unknown.isRated, isFalse);
    expect(QuestionMastery.unrated.isRated, isFalse);
    expect(QuestionMastery.unmastered.isRated, isTrue);
  });

  test('“错在哪”优先用首个出错点，没有再取与说明不重复的纠错反馈', () {
    final pointed = form()
      ..firstErrorPoint = '第 2 行移项时符号写反'
      ..gradeFeedback = '先改符号再代入';
    expect(pointed.wrongWhereText, '第 2 行移项时符号写反');

    // 没有出错点时用纠错反馈补上。
    final feedbackOnly = form()..gradeFeedback = '先改符号再代入';
    expect(feedbackOnly.wrongWhereText, '先改符号再代入');

    // 反馈与批改正文是同一句、或者两者都空时不重复显示。
    final repeated = form()
      ..gradeText = '先改符号再代入'
      ..gradeFeedback = '先改符号再代入';
    expect(repeated.wrongWhereText, isNull);
    expect(form().wrongWhereText, isNull);
  });

  test('编辑题目保留题干与参考解法', () {
    const edited = QuestionEditResult(stem: '新题干', referenceSolution: '新解法');
    expect(edited.stem, '新题干');
    expect(edited.referenceSolution, '新解法');
  });

  test('作答按行拆开，错行定位优先使用结构化 errorLine，再退回首个出错点', () {
    final split = form(answer: '第一行\n第二行');
    expect(split.answerLines, ['第一行', '第二行']);
    expect(split.errorLineIndex, isNull);
    expect((form()..firstErrorPoint = '第 2 行').errorLineIndex, 1);
    expect(
      (form()
            ..errorLine = 3
            ..firstErrorPoint = '第 1 行')
          .errorLineIndex,
      2,
    );
    expect(
      (form()
            ..errorLine = 9
            ..firstErrorPoint = '第 2 行')
          .errorLineIndex,
      1,
    );
  });

  test('错行定位认第几行与中文数字，对不上时退回原文包含匹配，再对不上留空', () {
    final lines = [
      '设 u = x，dv = eˣ dx',
      '原式 = x·eˣ − ∫ eˣ dx',
      '= e − (e⁰ − e¹)',
    ];
    expect(firstErrorLineIndex('第 3 行代入上下限时出错', lines), 2);
    expect(firstErrorLineIndex('第三步移项', lines), 2);
    expect(firstErrorLineIndex('第十行', List.filled(12, '行')), 9);
    expect(firstErrorLineIndex('第一百零二行', List.filled(105, '行')), 101);
    expect(firstErrorLineIndex('这里两边除以 2 得到结果为 3', ['先移项', '两边除以 2 得到结果']), 1);
    expect(firstErrorLineIndex('求导之后', ['第一步求导之后代入原式', '再化简']), 0);
    expect(firstErrorLineIndex('与作答对不上的一处', lines), isNull);
    expect(firstErrorLineIndex(null, lines), isNull);
    expect(firstErrorLineIndex('第 3 行', const []), isNull);
  });

  test('没选对错时不安排新日期，手动改档直接走覆盖规则', () {
    final keeping = form(
      masteryBefore: QuestionMastery.basic,
      intervalBefore: 6,
    );
    final kept = keeping.masteryPlan(
      verdict: null,
      manualOverride: null,
      now: now,
    );
    expect(kept.mastery, QuestionMastery.basic);
    expect(kept.nextReviewAt, isNull);

    final overridden = keeping.masteryPlan(
      verdict: true,
      manualOverride: QuestionMastery.mastered,
      now: now,
    );
    expect(overridden.mastery, QuestionMastery.mastered);
    expect(overridden.nextReviewAt, isNull);

    final wrong = keeping.masteryPlan(
      verdict: false,
      manualOverride: null,
      now: now,
    );
    expect(wrong.mastery, QuestionMastery.basic);
    expect(wrong.nextReviewAt, now.add(const Duration(days: 1)));
  });

  test('下次复习的说法：今天与多天', () {
    expect(nextReviewText(DateTime(2026, 12, 17, 20), now), '12月17日（今天）');
    expect(nextReviewText(DateTime(2026, 12, 20), now), '12月20日（3 天后）');
  });
}

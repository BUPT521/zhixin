import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';

/// 题目与作答的派生读法：批改结论、标签分组、到期判断与来源链接。
void main() {
  test('批改结论读到坏 JSON 或非对象时给空', () {
    expect(AttemptGrading.decode('{不是 JSON'), isNull);
    expect(AttemptGrading.decode('   '), isNull);
    expect(AttemptGrading.decode('[1, 2]'), isNull);
    expect(AttemptGrading.decode(null), isNull);
    expect(
      AttemptGrading.decode('{"result":"partial"}')!.result,
      AttemptModelResult.partial,
    );
    expect(
      AttemptGrading.decode({'result': 'partial'})!.result,
      AttemptModelResult.partial,
    );
  });

  test('只有全空字段的批改结论算空，未知结果不写回', () {
    expect(const AttemptGrading().isEmpty, isTrue);
    expect(const AttemptGrading(basis: '因为').isEmpty, isFalse);
    expect(const AttemptGrading(extra: {'新字段': 1}).isEmpty, isFalse);
    expect(
      const AttemptGrading(result: AttemptModelResult.unknown).toJson(),
      isEmpty,
      reason: '未知结果写回会让下次读成“已有结论”',
    );
  });

  test('常用标签单独分出，标签名按稳定顺序读出', () {
    const question = Question(
      id: 'question-1',
      tags: [
        Tag(id: 'tag-3', title: 'C'),
        Tag(id: 'tag-1', title: 'A', isPinned: true),
        Tag(id: 'tag-2', title: 'B', isPinned: true),
      ],
    );

    expect(question.pinnedTags.map((tag) => tag.title), ['A', 'B']);
    expect(question.looseTags.map((tag) => tag.title), ['C']);
    expect(question.tagNames, ['A', 'B', 'C']);
  });

  test('来源讨论链接给出会话主键与精确到的消息主键', () {
    final linked = Question(
      id: 'question-1',
      originLink: ZhixinLink.conversation(
        'conversation-1',
        messageId: 'message-1',
      ),
    );
    expect(linked.conversationId, 'conversation-1');
    expect(linked.originMessageId, 'message-1');

    final conversationOnly = Question(
      id: 'question-2',
      originLink: ZhixinLink.conversation('conversation-1'),
    );
    expect(conversationOnly.conversationId, 'conversation-1');
    expect(conversationOnly.originMessageId, isNull);

    expect(const Question(id: 'question-3').conversationId, isNull);
    expect(const Question(id: 'question-3').originMessageId, isNull);
  });

  test('到期队列只收未删除、未掌握且到期时间不晚于现在的题目', () {
    final now = DateTime.utc(2026, 12, 22, 10);
    Question due(
      DateTime? nextReviewAt, {
      QuestionMastery mastery = QuestionMastery.basic,
      DateTime? deletedAt,
    }) => Question(
      id: 'question-1',
      mastery: mastery,
      nextReviewAt: nextReviewAt,
      deletedAt: deletedAt,
    );

    expect(due(now).isDueAt(now), isTrue, reason: '正好到期算到期');
    expect(due(now.subtract(const Duration(minutes: 1))).isDueAt(now), isTrue);
    expect(due(now.add(const Duration(minutes: 1))).isDueAt(now), isFalse);
    expect(due(null).isDueAt(now), isFalse, reason: '没有到期时间不进今日待复习');
    expect(
      due(now, mastery: QuestionMastery.mastered).isDueAt(now),
      isFalse,
      reason: '已掌握不再复习',
    );
    expect(due(now, deletedAt: now).isDueAt(now), isFalse);
    expect(
      due(now.toLocal()).isDueAt(now),
      isTrue,
      reason: '存储里可能是本地时区写下的时刻，按同一时刻比较',
    );
  });

  test('题目与作答的删除、草稿状态按各自字段判断', () {
    const draft = Attempt(id: 'attempt-1', questionId: 'question-1');
    final question = Question(
      id: 'question-1',
      deletedAt: DateTime.utc(2026, 12, 22),
      openDraft: draft,
    );
    expect(question.deleted, isTrue);
    expect(question.hasOpenDraft, isTrue);
    expect(const Question(id: 'question-2').hasOpenDraft, isFalse);

    expect(draft.isOpen, isTrue);
    expect(draft.deleted, isFalse);

    final removed = Attempt(
      id: 'attempt-2',
      questionId: 'question-1',
      deletedAt: DateTime.utc(2026, 12, 22),
    );
    expect(removed.deleted, isTrue);
  });

  test('作答把批改结论摊开成四个只读字段', () {
    final attempt = Attempt(
      id: 'attempt-1',
      questionId: 'question-1',
      grading: const AttemptGrading(
        result: AttemptModelResult.partial,
        basis: '结论正确，过程跳步',
        firstErrorPoint: '第二行',
        suggestedMastery: QuestionMastery.vague,
      ),
    );
    expect(attempt.modelResult, AttemptModelResult.partial);
    expect(attempt.modelBasis, '结论正确，过程跳步');
    expect(attempt.firstErrorPoint, '第二行');
    expect(attempt.suggestedMastery, QuestionMastery.vague);

    const noGrading = Attempt(id: 'attempt-2', questionId: 'question-1');
    expect(noGrading.modelResult, isNull);
    expect(noGrading.modelBasis, isNull);
    expect(noGrading.firstErrorPoint, isNull);
    expect(noGrading.suggestedMastery, isNull);
  });

  test('补作答图片与改判时其他字段原样保留', () {
    final submittedAt = DateTime.utc(2026, 12, 22, 9);
    final original = Attempt(
      id: 'attempt-1',
      questionId: 'question-1',
      answerText: '答案',
      approach: '先求特征值',
      submittedAt: submittedAt,
    );

    final changed = original.copyWith(
      imageHashes: const ['hash-1', 'hash-2'],
      isCorrect: false,
    );
    expect(changed.imageHashes, ['hash-1', 'hash-2']);
    expect(changed.isCorrect, isFalse);
    expect(changed.answerText, '答案');
    expect(changed.approach, '先求特征值');
    expect(changed.submittedAt, submittedAt);
    expect(original.imageHashes, isEmpty, reason: '原记录不被改动');
  });
}

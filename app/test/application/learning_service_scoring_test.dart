import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/domain/rules/notices.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 固定回答的模型替身；默认配置为空，测试图片时显式打开。
class _FakeAi implements BuddyAi {
  _FakeAi({this.reply = const BuddyReply(text: '先看条件概率的定义。')});

  BuddyReply reply;
  int calls = 0;
  LlmConfig? modelConfig;

  @override
  Future<Result<LlmConfig?>> config() async => Success(modelConfig);

  @override
  Future<BuddyReply> ask({
    required BuddyContext context,
    required List<ChatMessage> history,
    required String text,
    String? inputMessageId,
    List<LlmImage> images = const [],
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
    LlmConfigSnapshot? configSnapshot,
  }) async {
    calls++;
    return reply;
  }
}

class _Rig {
  _Rig({
    required this.db,
    required this.learning,
    required this.questions,
    required this.attempts,
    required this.ai,
  });

  final TestRig db;
  final LearningService learning;
  final QuestionRepository questions;
  final AttemptRepository attempts;
  final _FakeAi ai;

  Future<void> close() => db.close();
}

Future<_Rig> _buildRig({
  BuddyReply reply = const BuddyReply(text: '先看条件概率的定义。'),
}) async {
  final rig = await openTestRig();
  final runtime = testRuntime(filesDir: () => rig.filesDir);
  final questions = QuestionRepository(rig.db);
  final attempts = AttemptRepository(rig.db);
  final conversations = ConversationRepository(rig.db);
  final memories = MemoryRepository(rig.db);
  final receipts = ActionReceiptRepository(rig.db);
  final tasks = TaskRepository(rig.db);
  final ai = _FakeAi(reply: reply);
  final learning = LearningService(
    questions: questions,
    attempts: attempts,
    conversations: conversations,
    memories: memories,
    receipts: receipts,
    tasks: tasks,
    ai: ai,
    context: ContextService(
      tasks: tasks,
      attempts: attempts,
      memories: memories,
      conversations: conversations,
      materials: MaterialRepository(rig.db),
      runtime: runtime,
    ),
    runtime: runtime,
    transactions: rig.transactions,
    assets: rig.assets,
    cache: rig.cache,
  );
  return _Rig(
    db: rig,
    learning: learning,
    questions: questions,
    attempts: attempts,
    ai: ai,
  );
}

Future<Map<String, Object?>> _receipt(TestRig rig, String id) async =>
    (await selectRows(
      rig.db,
      'action_receipt',
      where: 'id = ?',
      whereArgs: [id],
    )).single;

void main() {
  test('同一次作答重批为正确后清除旧错点和建议，撤销重批恢复原判', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final learning = rig.learning;
    final question = await learning.capture(stem: '求 1 + 1');
    final draft = await learning.openAttempt(question);
    await learning.saveDraft(attemptId: draft.id, draftText: '相加\n2');
    await rig.db.db.execute(
      'UPDATE attempt SET grading_json = ? WHERE id = ?',
      ['{"extension":42}', draft.id],
    );
    rig.ai.reply = BuddyReply(
      text: '第二行有误。',
      gradeResult: GradeAttemptDraft(
        attemptId: draft.id,
        modelResult: AttemptModelResult.wrong,
        modelBasis: '加法结果错误',
        firstErrorPoint: '相加',
        errorLine: 2,
        suggestedMastery: QuestionMastery.unmastered,
        suggestedTags: const ['加法'],
      ),
    );
    await learning.help(questionId: question, mode: BuddyMode.grade);
    final original = await learning.loadQuestion(question);
    expect(original.tagProposals.single.tags, ['加法']);
    rig.ai.reply = BuddyReply(
      text: '重新核对后答案正确。',
      gradeResult: GradeAttemptDraft(
        attemptId: draft.id,
        modelResult: AttemptModelResult.correct,
      ),
    );
    await learning.help(questionId: question, mode: BuddyMode.grade);
    final retried = await learning.loadQuestion(question);
    final latest = retried.openAttempt!;
    expect(latest.modelResult, AttemptModelResult.correct);
    expect(latest.isCorrect, isNull);
    expect(latest.errorLine, isNull);
    expect(latest.firstErrorPoint, isNull);
    expect(latest.modelBasis, isNull);
    expect(latest.grading!.suggestedMastery, isNull);
    expect(latest.grading!.suggestedTags, isEmpty);
    expect(latest.grading!.extra, {'extension': 42});
    expect(retried.tagProposals, isEmpty);

    final undo = UndoService(
      receipts: learning.receipts,
      transactions: rig.db.transactions,
    );
    await undo.undoReceipt(
      retried.recentMessages.last.payload!.operations.single.receiptId,
    );
    final restored = await learning.loadQuestion(question);
    expect(
      restored.openAttempt!.grading!.toJson(),
      original.openAttempt!.grading!.toJson(),
    );
    expect(restored.tagProposals.single.tags, ['加法']);
  });

  test('建议标签只接受本题当前提案，撤销后可重新决定，忽略后不能再次采用', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final learning = rig.learning;
    final question = await learning.capture(stem: '求 2 的平方');
    final other = await learning.capture(stem: '求极限');
    final draft = await learning.openAttempt(question);
    rig.ai.reply = BuddyReply(
      text: '结果正确。',
      gradeResult: GradeAttemptDraft(
        attemptId: draft.id,
        modelResult: AttemptModelResult.correct,
        suggestedTags: const ['乘方'],
      ),
    );
    await learning.help(questionId: question, mode: BuddyMode.grade);
    final card = (await learning.loadQuestion(question)).tagProposals.single;
    Future<WriteResult> accept(String id, {List<String>? tags}) =>
        learning.acceptSuggestedTags(
          questionId: id,
          messageId: card.messageId,
          proposalId: card.proposalId,
          tags: tags ?? card.tags,
        );
    Future<void> dismiss() => learning.dismissSuggestedTags(
      messageId: card.messageId,
      proposalId: card.proposalId,
    );
    final rejected = throwsA(isA<UserFailure>());
    await expectLater(accept(other), rejected);
    await expectLater(accept(question, tags: ['旧建议']), rejected);
    expect((await rig.questions.load(other))!.tagNames, isEmpty);
    final receipt = (await accept(question)).receiptId!;
    await expectLater(accept(question), rejected);
    await expectLater(dismiss(), rejected);
    final accepted = await learning.loadQuestion(question);
    expect(accepted.tagProposals.single.receiptId, receipt);
    expect(accepted.question.tagNames, ['乘方']);
    final undo = UndoService(
      receipts: learning.receipts,
      transactions: rig.db.transactions,
    );
    await undo.undoReceipt(receipt);
    await dismiss();
    await expectLater(accept(question), rejected);
    final dismissed = await learning.loadQuestion(question);
    expect(dismissed.tagProposals, isEmpty);
    expect(dismissed.question.tagNames, isEmpty);
    expect((await learning.receipts.active()).map((item) => item.actionKind), [
      'grade_attempt',
    ]);
  });

  test('提交作答按答错、未判定与手动掌握度分别推进调度', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final learning = rig.learning;

    // 答错：已掌握降一档为模糊，次日重新到期。
    final mastered = await rig.questions.create(
      stem: '已经掌握的题',
      mastery: QuestionMastery.mastered,
      intervalDays: 10,
    );
    final masteredAttempt = await rig.attempts.ensureOpen(mastered);
    await learning.submit(
      attemptId: masteredAttempt.id,
      answerText: '还是算错了',
      isCorrect: false,
    );
    var question = (await rig.questions.load(mastered))!;
    expect(question.mastery, QuestionMastery.vague);
    expect(question.intervalDays, 1);
    expect(question.nextReviewAt, isNotNull);

    // 未判定：保持当前档位，按原间隔进入下一次复习，同时写入传入的标签。
    final open = await rig.questions.create(
      stem: '还没对答案的题',
      mastery: QuestionMastery.basic,
      intervalDays: 4,
    );
    final openAttempt = await rig.attempts.ensureOpen(open);
    await learning.submit(
      attemptId: openAttempt.id,
      answerText: '写完了但没判对错',
      isCorrect: null,
      tagNames: const ['新标签'],
    );
    question = (await rig.questions.load(open))!;
    expect(question.mastery, QuestionMastery.basic);
    expect(question.intervalDays, 4);
    expect(question.nextReviewAt, isNotNull);
    expect(question.tagNames, ['新标签']);

    // 手动标为已掌握：立刻退出到期队列，回执写明这次结算。
    final manual = await rig.questions.create(stem: '手动标为已掌握');
    final manualAttempt = await rig.attempts.ensureOpen(manual);
    final manualResult = await learning.submit(
      attemptId: manualAttempt.id,
      answerText: '独立做对了',
      isCorrect: true,
      masteryOverride: QuestionMastery.mastered,
    );
    expect(manualResult.changed, isTrue);
    expect(manualResult.receiptId, isNotNull);
    expect(
      (await _receipt(rig.db, manualResult.receiptId!))['summary'],
      '提交作答（已掌握）',
    );
    question = (await rig.questions.load(manual))!;
    expect(question.mastery, QuestionMastery.mastered);
    expect(question.nextReviewAt, isNull);

    // 手动选“未知”等同没有指定，走常规判分而不是写一个未知档。
    final unknownOverride = await rig.questions.create(stem: '手动选未知');
    final unknownAttempt = await rig.attempts.ensureOpen(unknownOverride);
    await learning.submit(
      attemptId: unknownAttempt.id,
      answerText: '独立做对了',
      isCorrect: true,
      masteryOverride: QuestionMastery.unknown,
    );
    question = (await rig.questions.load(unknownOverride))!;
    expect(question.mastery, QuestionMastery.basic);
    expect(question.nextReviewAt, isNotNull);

    // 借助提示答对归入模糊，间隔不超过三天。
    final hinted = await rig.questions.create(stem: '看提示之后答对');
    final hintedAttempt = await rig.attempts.ensureOpen(hinted);
    await rig.attempts.markUsedHint(hintedAttempt.id);
    await learning.submit(
      attemptId: hintedAttempt.id,
      answerText: '按提示重写',
      isCorrect: true,
    );
    question = (await rig.questions.load(hinted))!;
    expect(question.mastery, QuestionMastery.vague);
    expect(question.intervalDays, lessThanOrEqualTo(3));
  });

  test('停止且没有正文的提示不写入消息，返回结果转发收尾状态', () async {
    final rig = await _buildRig(
      reply: const BuddyReply(text: '', stopped: true),
    );
    addTearDown(rig.close);
    final questionId = await rig.questions.create(stem: '条件概率怎么算');

    final result = await rig.learning.help(
      questionId: questionId,
      mode: BuddyMode.hint,
    );

    expect(rig.ai.calls, 1);
    expect(result.text, '');
    expect(result.stopped, isTrue);
    expect(result.fromModel, isFalse);
    expect(result.interrupted, isFalse);
    expect(result.notices, contains(Notice.userStopped));
    expect(result.usedHint, isFalse);
    expect(result.attempt.usedHint, isFalse);
    final view = await rig.learning.loadQuestion(questionId);
    expect(view.recentMessages, isEmpty);
  });

  test('批改时题图没有发出去，模型结论不写进作答', () async {
    final rig = await _buildRig(reply: const BuddyReply(text: '看起来是对的。'));
    addTearDown(rig.close);
    final questionId = await rig.questions.create(
      stem: '题干在这里',
      imageHashes: const ['missing-image'],
    );
    await rig.attempts.ensureOpen(questionId);

    final result = await rig.learning.help(
      questionId: questionId,
      mode: BuddyMode.grade,
    );

    expect(rig.ai.calls, 0);
    expect(result.gradeResult, isNull);
    expect(result.outcome.omittedImages, isNotEmpty);
    expect(result.outcome.notices, contains(Notice.modelNotConfigured));
    expect(result.outcome.notices, contains(Notice.noSendableContent));
    final view = await rig.learning.loadQuestion(questionId);
    expect(view.recentMessages, isEmpty);
    expect(view.attempts.single.grading, isNull);
  });

  for (final enabled in [false, true]) {
    test('作答图${enabled ? '缺失' : '上传关闭'}时不凭补充文字批改，不生成判定或回执', () async {
      final rig = await _buildRig();
      addTearDown(rig.close);
      rig.ai.modelConfig = LlmConfig(allowImages: enabled);
      final question = await rig.learning.capture(stem: '求 1 + 1');
      final attempt = await rig.learning.openAttempt(question);
      await rig.learning.saveDraft(
        attemptId: attempt.id,
        draftText: '第二行有修改',
        imageHashes: const ['missing-answer'],
      );

      final result = await rig.learning.help(
        questionId: question,
        mode: BuddyMode.grade,
      );
      expect(rig.ai.calls, 0);
      expect(result.gradeResult, isNull);
      expect(result.outcome.notices, contains(Notice.imagesUnavailable));
      expect(result.outcome.notices, contains(Notice.noSendableContent));
      final view = await rig.learning.loadQuestion(question);
      expect(view.attempts.single.grading, isNull);
      expect(view.attempts.single.answerText, '第二行有修改');
      expect(view.recentMessages, isEmpty);
      expect(
        await selectRows(
          rig.db.db,
          'action_receipt',
          where: 'action_kind = ?',
          whereArgs: ['grade_attempt'],
        ),
        isEmpty,
      );
    });
  }

  test('讲解消息写进这次作答的专属线程并记为借助提示', () async {
    final rig = await _buildRig(reply: const BuddyReply(text: '第一步先写条件。'));
    addTearDown(rig.close);
    final questionId = await rig.questions.create(stem: '条件概率怎么算');

    final result = await rig.learning.help(
      questionId: questionId,
      mode: BuddyMode.explain,
    );

    expect(result.text, '第一步先写条件。');
    expect(result.fromModel, isTrue);
    expect(result.usedHint, isTrue);
    expect(result.attempt.usedHint, isTrue);
    final view = await rig.learning.loadQuestion(questionId);
    final message = view.recentMessages.single;
    expect(message.role, MessageRole.assistant);
    expect(message.helpKind, MessageHelpKind.explain);
    expect(message.attemptId, view.openAttempt!.id);
    expect(view.helpThreadId, message.conversationId);
  });

  test('闲聊模式的回答按普通消息写入，不带提示类型', () async {
    final rig = await _buildRig(reply: const BuddyReply(text: '接着聊聊这道题。'));
    addTearDown(rig.close);
    final questionId = await rig.questions.create(stem: '条件概率怎么算');

    final result = await rig.learning.help(
      questionId: questionId,
      mode: BuddyMode.chat,
    );

    expect(result.text, '接着聊聊这道题。');
    expect(result.usedHint, isFalse);
    final view = await rig.learning.loadQuestion(questionId);
    final message = view.recentMessages.single;
    expect(message.role, MessageRole.assistant);
    expect(message.helpKind, isNull);
    expect(message.attemptId, view.openAttempt!.id);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/counting_database.dart';
import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 只读视图不调用模型；这里只需要一个能通过装配的替身。
class _UnusedAi implements BuddyAi {
  @override
  Future<Result<LlmConfig?>> config() async => const Success(null);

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
  }) => throw UnsupportedError('只读视图不调用模型');
}

class _Rig {
  _Rig({
    required this.db,
    required this.learning,
    required this.questions,
    required this.attempts,
    required this.conversations,
    required this.tasks,
    required this.counted,
  });

  final TestRig db;
  final LearningService learning;
  final QuestionRepository questions;
  final AttemptRepository attempts;
  final ConversationRepository conversations;
  final TaskRepository tasks;
  final CountingDatabase counted;

  Future<void> close() => db.close();
}

Future<_Rig> _buildRig({TimePolicy Function()? policy}) async {
  final rig = await openTestRig();
  final runtime = testRuntime(policy: policy);
  final questions = QuestionRepository(rig.db);
  final attempts = AttemptRepository(rig.db);
  final counted = CountingDatabase(rig.db);
  final conversations = ConversationRepository(counted);
  final memories = MemoryRepository(rig.db);
  final receipts = ActionReceiptRepository(counted);
  final tasks = TaskRepository(rig.db);
  final learning = LearningService(
    questions: questions,
    attempts: attempts,
    conversations: conversations,
    memories: memories,
    receipts: receipts,
    tasks: tasks,
    ai: _UnusedAi(),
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
    counted: counted,
    db: rig,
    learning: learning,
    questions: questions,
    attempts: attempts,
    conversations: conversations,
    tasks: tasks,
  );
}

void main() {
  test('同一作答的多条求助记录按最后消息汇总，空记录和已删除的父项不参与', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final question = await rig.learning.capture(stem: '核对化简过程');
    final attempt = await rig.learning.openAttempt(question);
    final conversations = rig.conversations;
    Future<String> thread() =>
        conversations.create(title: '化简过程', attemptId: attempt.id);
    final first = await thread(),
        second = await thread(),
        empty = await thread();
    await conversations.append(
      first,
      role: MessageRole.assistant,
      content: '第一条提示',
      helpKind: MessageHelpKind.hint,
    );
    await conversations.append(
      second,
      role: MessageRole.assistant,
      content: '另一台设备上的批改',
      helpKind: MessageHelpKind.grade,
    );
    await conversations.append(
      first,
      role: MessageRole.user,
      imageHashes: ['c' * 64],
    );
    await conversations.append(
      empty,
      role: MessageRole.assistant,
      payload: const ChatMessagePayload(stopped: true),
    );
    final visible = (await rig.learning.loadQuestion(question))
        .helpThreadPreviews;
    expect(visible.map((m) => m.conversationId), [first, second]);
    expect(visible.first.hasImages, isTrue);
    // 同步先到父级的删除记录，不能靠子项恰好同时删除来保证过滤。
    await rig.db.db.execute(
      'UPDATE conversation SET deleted_at = updated_at WHERE id = ?',
      [first],
    );
    final single = await rig.learning.loadQuestion(question);
    expect(single.helpThreadPreviews.single.content, '另一台设备上的批改');
    expect(
      (await conversations.helpKindsForAttempts([attempt.id]))[attempt.id],
      [MessageHelpKind.grade],
    );
    await rig.attempts.delete(attempt.id);
    final removed = await rig.learning.loadQuestion(question);
    expect(removed.recentMessages, isEmpty);
    expect(removed.helpThreadPreviews, isEmpty);
    expect(await conversations.helpKindsForAttempts([attempt.id]), isEmpty);
  });

  test('作答与建议标签增加时，最近求助和撤销状态的查询次数不变', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final question = await rig.questions.create(stem: '多次练习');
    final receipts = rig.learning.receipts;
    final threads = <String, String>{};
    int? baseline;
    for (var i = 1; i <= 8; i++) {
      final attempt = await rig.attempts.ensureOpen(question);
      await rig.attempts.submit(attempt.id, answerText: '作答 $i');
      if (i <= 4) {
        await rig.attempts.setModelAssessment(
          attempt.id,
          result: AttemptModelResult.correct,
          suggestedTags: ['标签 $i'],
        );
        final thread = await rig.conversations.create(
          title: '求助 $i',
          attemptId: attempt.id,
        );
        threads[attempt.id] = thread;
        final receipt = await receipts.create(
          actionKind: 'accept_tags',
          summary: '采用标签',
          undoPayloadJson: '{}',
        );
        if (i == 1) await receipts.markReverted(receipt);
        await rig.conversations.append(
          thread,
          role: MessageRole.assistant,
          content: '建议',
          payload: const ChatMessagePayload()
              .addTagProposal(id: attempt.id, tags: ['标签 $i'])
              .resolveTagProposal(
                attempt.id,
                accepted: true,
                receiptId: receipt,
              ),
        );
      }
      if (i != 1 && i != 8) continue;
      rig.counted.selects = 0;
      final view = await rig.learning.loadQuestion(question);
      final latest = view.attempts.firstWhere((a) => threads.containsKey(a.id));
      expect(view.helpThreadId, threads[latest.id]);
      expect(view.tagProposals, hasLength(threads.length));
      expect(view.tagProposals.where((p) => p.receiptReverted).single.tags, [
        '标签 1',
      ]);
      baseline ??= rig.counted.selects;
      expect(rig.counted.selects, baseline);
    }
  });

  test('删除回执按码位截取题干，保留第 20 位的数学符号', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final prefix = '题' * 19;
    final id = await rig.questions.create(stem: '$prefix𝑥²');
    await rig.learning.deleteQuestion(id);
    final receipt = (await rig.learning.receipts.active()).single;
    expect(receipt.summary, '删除题目：$prefix𝑥…');
  });

  test('记录筛选条件只在设置了某一项时生效，复制时保留其余条件', () {
    const none = RecordsFilter.none;
    expect(none.isActive, isFalse);
    final byGoal = none.withGoal(goalId: 'goal-1');
    expect(byGoal.isActive, isTrue);
    expect(byGoal.goalId, 'goal-1');
    expect(byGoal.unassignedOnly, isFalse);

    final unassigned = byGoal.withGoal(unassigned: true);
    expect(unassigned.goalId, isNull);
    expect(unassigned.unassignedOnly, isTrue);

    final byMastery = byGoal.withMastery(QuestionMastery.basic);
    expect(byMastery.mastery, QuestionMastery.basic);
    expect(byMastery.goalId, 'goal-1');

    final byTag = byMastery.withTag('代数');
    expect(byTag.tagName, '代数');
    expect(byTag.mastery, QuestionMastery.basic);
    expect(byTag, byTag.withTag('代数'));
    expect(byTag, isNot(byTag.withTag('几何')));
    expect(byTag.hashCode, byTag.withTag('代数').hashCode);
  });

  test('未归属筛选只保留没有归属的讨论与题目', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final goalId = await rig.tasks.createGoal(title: '概率论期末');
    final owned = await rig.questions.create(stem: '有归属的题', goalId: goalId);
    final loose = await rig.questions.create(stem: '没归属的题');
    final ownedConversation = await rig.conversations.create(
      title: '有归属的讨论',
      goalId: goalId,
    );
    final looseConversation = await rig.conversations.create(title: '没归属的讨论');

    final view = await rig.learning.recordsView(
      filter: const RecordsFilter(unassignedOnly: true),
    );

    expect(view.records.map((record) => record.id), [looseConversation]);
    expect(view.questions.map((question) => question.id), [loose]);
    expect(
      view.questions.map((question) => question.id),
      isNot(contains(owned)),
    );
    expect(
      view.records.map((record) => record.id),
      isNot(contains(ownedConversation)),
    );
    expect(view.goals.map((goal) => goal.id), contains(goalId));
    expect(view.tags, isEmpty);
  });

  test('到期题目与到期数量按运行环境的固定时间计算', () async {
    final now = DateTime.utc(2026, 12, 22, 12);
    final rig = await _buildRig(policy: () => TimePolicy(clock: () => now));
    addTearDown(rig.close);
    final due = await rig.questions.create(
      stem: '到期题',
      nextReviewAt: now.subtract(const Duration(minutes: 1)),
    );
    await rig.questions.create(
      stem: '未到期题',
      nextReviewAt: now.add(const Duration(days: 1)),
    );
    await rig.questions.create(stem: '未排期题');

    expect((await rig.learning.dueQuestions()).map((q) => q.id), [due]);
    expect(await rig.learning.dueQuestionCount(), 1);
  });

  test('相似题按共同标签与题干相似度挑选，题目不在时返回空', () async {
    final rig = await _buildRig();
    addTearDown(rig.close);
    final source = await rig.questions.create(
      stem: '求条件概率 P(A|B)',
      tags: ['概率', '条件'],
    );
    final sameTag = await rig.questions.create(stem: '贝叶斯公式怎么用', tags: ['概率']);
    final similarStem = await rig.questions.create(stem: '求条件概率 P(A|B) 的值');
    await rig.questions.create(stem: '矩阵的秩怎么求', tags: ['线代']);

    final similar = await rig.learning.similarQuestions(source);
    expect(similar.map((item) => item.question.id), [sameTag, similarStem]);
    expect(similar.first.sharedTags, ['概率']);
    expect(similar.first.sharesTag, isTrue);
    expect(similar.last.sharesTag, isFalse);
    expect(similar.last.stemSimilarity, greaterThan(0.5));
    expect(
      (await rig.learning.similarQuestions(
        source,
        limit: 1,
      )).single.question.id,
      sameTag,
    );
    expect(await rig.learning.similarQuestions('question-404'), isEmpty);
  });
}

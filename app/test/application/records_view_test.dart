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
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/domain/models/question.dart';

import '../support/counting_database.dart';
import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 记录页读取不调用模型；这里只需要一个能通过装配的替身。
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
  }) => throw UnsupportedError('记录页读取不调用模型');
}

void main() {
  test('题库先按到期与标签筛选，再分页；多标签题分别计入每组', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final questions = QuestionRepository(rig.db);
    final now = DateTime(2026, 12, 22, 12);
    final oldest = await questions.create(
      stem: '旧题',
      tags: ['甲', '乙'],
      nextReviewAt: now.subtract(const Duration(minutes: 1)),
    );
    for (var i = 0; i < 201; i++) {
      await questions.create(stem: '新题$i');
    }
    expect(
      (await questions.list(limit: 30)).map((q) => q.id),
      isNot(contains(oldest)),
    );
    for (final due in [
      RecordsDueFilter.overdue,
      RecordsDueFilter.today,
      RecordsDueFilter.threeDays,
    ]) {
      final rows = await questions.list(limit: 30, dueFilter: due, now: now);
      expect(rows.single.id, oldest);
    }
    expect((await questions.list(limit: 30, tagName: '乙')).single.id, oldest);
    expect(
      await questions.list(dueFilter: RecordsDueFilter.unscheduled),
      hasLength(201),
    );
    final counts = await questions.masteryByTag();
    expect(counts, hasLength(2));
    for (final group in counts.values) {
      expect(group[QuestionMastery.unrated], 1);
      expect(group[QuestionMastery.unmastered], isNull);
    }
    await questions.delete(oldest);
    expect(await questions.masteryByTag(), isEmpty);
  });

  test('记录页的语句数不随一页题目增加：每页固定六条生成查询且没有原生查询', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final counted = CountingDatabase(rig.db);
    final questions = QuestionRepository(counted);
    final attempts = AttemptRepository(counted);
    final conversations = ConversationRepository(counted);
    final memories = MemoryRepository(counted);
    final receipts = ActionReceiptRepository(counted);
    final tasks = TaskRepository(counted);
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
        materials: MaterialRepository(counted),
        runtime: testRuntime(),
      ),
      runtime: testRuntime(),
      transactions: rig.transactions,
    );

    Future<String> seed(int index) async {
      final id = await questions.create(stem: '第 $index 题');
      await attempts.ensureOpen(id);
      await questions.setTags(id, ['标签 $index']);
      return id;
    }

    for (var index = 0; index < 2; index++) {
      await seed(index);
    }
    counted.selects = 0;
    counted.rawReads = 0;
    var view = await learning.recordsView(limit: 30);
    final twoQuestions = counted.selects;
    expect(twoQuestions, 6, reason: '目标、记录、题目、批量关联各一条，页内作答两条');
    expect(counted.rawReads, 0);

    for (var index = 2; index < 24; index++) {
      await seed(index);
    }
    counted.selects = 0;
    counted.rawReads = 0;
    view = await learning.recordsView(limit: 30);
    expect(counted.selects, twoQuestions, reason: '一页题目共用固定条数的语句');
    expect(counted.rawReads, 0);

    expect(view.questions, hasLength(24));
    final first = view.questions.firstWhere((q) => q.stem == '第 0 题');
    expect(first.tagNames.single, '标签 0');
    expect(first.openDraft, isNotNull);
    expect(first.lastAttempt, isNull);
  });
}

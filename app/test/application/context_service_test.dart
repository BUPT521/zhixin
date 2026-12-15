import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/context_request.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/evidence_service.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/knowledge_tag_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

import 'package:zhixin/data/db/sql.dart';

void main() {
  test('回答上下文只做一次检索，材料页、较早讨论与作答一起取五条左右', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db, tags: KnowledgeTagRepository(db));
    final attempts = AttemptRepository(db);
    final conversations = ConversationRepository(db);
    final materials = MaterialRepository(db);
    final now = DateTime(2026, 11, 7, 20);
    final policy = TimePolicy(clock: () => now);
    final evidence = EvidenceService(repository: EvidenceRepository(db));
    final service = ContextService(
      tasks: tasks,
      attempts: attempts,
      questions: questions,
      memories: MemoryRepository(db),
      conversations: conversations,
      materials: materials,
      runtime: testRuntime(policy: () => policy),
      evidence: evidence,
    );
    final goal = await tasks.createGoal(title: '矩阵');

    final questionId = await questions.create(goalId: goal, stem: '求矩阵的秩');
    for (var index = 0; index < 4; index++) {
      final conversation = await conversations.create(
        title: '矩阵讨论 $index',
        goalId: goal,
      );
      await conversations.append(
        conversation,
        role: MessageRole.user,
        content: '矩阵的第 $index 个问题',
      );
      final attempt = await attempts.ensureOpen(questionId);
      await attempts.submit(
        attempt.id,
        answerText: '第 $index 次作答',
        isCorrect: true,
      );
    }
    final question = (await questions.byId(questionId))!;
    final material = await materials.create(title: '矩阵讲义', goalId: goal);
    for (var page = 1; page <= 6; page++) {
      await materials.addPage(
        materialId: material,
        pageNo: page,
        content: '第 $page 页讲矩阵的运算。',
      );
    }

    final context = await service.load(
      ContextRequest(question: question, goalId: goal, query: '矩阵'),
    );

    expect(context.recentAttempts, hasLength(4));
    expect(
      context.materialHits.length +
          context.relatedRecords.length +
          context.evidence.length,
      lessThanOrEqualTo(maxContextEvidenceHits),
      reason: '同一次检索合起来是五条左右的摘录，不再按三张表各读一遍',
    );
    expect(
      context.materialHits.length + context.relatedRecords.length,
      greaterThan(0),
    );
  });

  test('接续的材料页按位置去重，材料或页码不在时跳过', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final materials = MaterialRepository(db);
    final now = DateTime(2026, 11, 7, 20);
    final policy = TimePolicy(clock: () => now);
    final service = ContextService(
      tasks: tasks,
      attempts: AttemptRepository(db),
      memories: MemoryRepository(db),
      conversations: ConversationRepository(db),
      materials: materials,
      runtime: testRuntime(policy: () => policy),
    );
    final goal = await tasks.createGoal(title: '概率');
    final material = await materials.create(title: '概率讲义', goalId: goal);
    await materials.addPage(
      materialId: material,
      pageNo: 2,
      content: '第 2 页原文',
    );

    final context = await service.load(
      ContextRequest(
        goalId: goal,
        reusedPageKeys: [
          (material, 2),
          (material, 2),
          (material, 9),
          ('missing-material', 1),
        ],
      ),
    );

    expect(context.materialHits.map((hit) => hit.pageKey), [(material, 2)]);
    expect(context.materialHits.single.materialTitle, '概率讲义');
    expect(context.materialHits.single.content, '第 2 页原文');
  });

  test('同一道题答过多次时，每次尝试都进入当前题目的最近作答', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db, tags: KnowledgeTagRepository(db));
    final attempts = AttemptRepository(db);
    final conversations = ConversationRepository(db);
    final now = DateTime(2026, 11, 7, 20);
    final policy = TimePolicy(clock: () => now);
    final service = ContextService(
      tasks: tasks,
      attempts: attempts,
      questions: questions,
      memories: MemoryRepository(db),
      conversations: conversations,
      materials: MaterialRepository(db),
      runtime: testRuntime(policy: () => policy),
    );

    final convId = await conversations.create(title: '同一道题');
    await conversations.append(
      convId,
      role: MessageRole.user,
      content: '求条件概率',
    );
    final questionId = await questions.create(
      conversationId: convId,
      stem: '求条件概率',
    );
    for (var index = 0; index < 2; index++) {
      final attempt = await attempts.ensureOpen(questionId);
      await attempts.submit(
        attempt.id,
        answerText: '第 ${index + 1} 次',
        isCorrect: index == 1,
      );
    }
    final question = (await questions.byId(questionId))!;

    final context = await service.load(
      ContextRequest(
        mode: BuddyMode.chat,
        conversationId: convId,
        question: question,
      ),
    );

    expect(context.recentAttempts, hasLength(2));
    expect(context.recentAttempts.map((entry) => entry.question.id).toSet(), {
      questionId,
    });
    expect(context.recentAttempts.map((entry) => entry.attempt.answerText), [
      '第 2 次',
      '第 1 次',
    ]);
  });

  test('相关检索按本次目标范围读取，其他目标的不进入上下文', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db, tags: KnowledgeTagRepository(db));
    final attempts = AttemptRepository(db);
    final conversations = ConversationRepository(db);
    final now = DateTime(2026, 11, 7, 20);
    final policy = TimePolicy(clock: () => now);
    final service = ContextService(
      tasks: tasks,
      attempts: attempts,
      questions: questions,
      memories: MemoryRepository(db),
      conversations: conversations,
      materials: MaterialRepository(db),
      runtime: testRuntime(policy: () => policy),
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );

    final goalA = await tasks.createGoal(title: '概率论');
    final goalB = await tasks.createGoal(title: '线性代数');
    Future<String> createRecord(String? goalId, String text) async {
      final id = await conversations.create(title: text, goalId: goalId);
      await conversations.append(id, role: MessageRole.user, content: text);
      return id;
    }

    final inGoal = await createRecord(goalA, '概率题记录');
    final otherGoal = await createRecord(goalB, '概率无关的线代记录');
    final unassigned = await createRecord(null, '概率独立记录');

    final context = await service.load(
      ContextRequest(mode: BuddyMode.chat, goalId: goalA, query: '概率'),
    );
    final ids = {
      for (final record in context.relatedRecords) record.conversationId,
    };
    expect(ids, containsAll([inGoal, unassigned]));
    expect(ids, isNot(contains(otherGoal)));
  });

  test('无归属求助只读当前讨论，带入来源只对这一轮有效', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db, tags: KnowledgeTagRepository(db));
    final attempts = AttemptRepository(db);
    final conversations = ConversationRepository(db);
    final materials = MaterialRepository(db);
    final now = DateTime(2026, 11, 7, 20);
    final policy = TimePolicy(clock: () => now);
    final service = ContextService(
      tasks: tasks,
      attempts: attempts,
      questions: questions,
      memories: MemoryRepository(db),
      conversations: conversations,
      materials: materials,
      runtime: testRuntime(policy: () => policy),
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );

    Future<String> conversation(String title) async {
      final id = await conversations.create(title: title);
      await conversations.append(
        id,
        role: MessageRole.user,
        content: '条件概率和独立性有什么区别',
      );
      return id;
    }

    final current = await conversation('当前讨论');
    final other = await conversation('另一条无归属讨论');
    final material = await materials.create(title: '概率论讲义');
    await materials.addPage(
      materialId: material,
      pageNo: 1,
      content: '条件概率 P(A|B)=P(AB)/P(B)。',
    );
    final otherMessage =
        (await selectRows(
              db,
              'message',
              columns: ['id'],
              where: 'conversation_id = ?',
              whereArgs: [other],
              orderBy: 'id DESC',
              limit: 1,
            )).single['id']!
            as String;

    final onlyCurrent = await service.load(
      ContextRequest(query: '条件概率', conversationId: current),
    );
    // 当前讨论本身通过历史消息带入，不重复列进“较早的相关记录”。
    expect(onlyCurrent.relatedRecords, isEmpty);
    expect(onlyCurrent.materialHits, isEmpty);

    // 问题本身不命中带入的来源，这两条仍要进入上下文：用户点“加入本次回答”
    // 之后，来源不靠关键词命中才出现（Issue #22）。
    final brought = await service.load(
      ContextRequest(
        query: '矩阵的秩怎么求',
        conversationId: current,
        broughtIdentities: {
          'message:$otherMessage',
          'material_page:$material:1',
        },
      ),
    );
    expect(
      brought.relatedRecords.map((record) => record.conversationId),
      contains(other),
    );
    expect(
      brought.materialHits.map((hit) => (hit.materialId, hit.pageNo)),
      contains((material, 1)),
    );

    // 下一轮没有带入时，只读当前记录。
    final nextTurn = await service.load(
      ContextRequest(query: '条件概率', conversationId: current),
    );
    expect(
      nextTurn.relatedRecords.map((record) => record.conversationId),
      isNot(contains(other)),
    );
    expect(nextTurn.materialHits, isEmpty);
  });
  test('两门课的同名概念互不串入回答范围', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final conversations = ConversationRepository(db);
    final now = DateTime(2026, 11, 7, 20);
    final policy = TimePolicy(clock: () => now);
    final service = ContextService(
      tasks: tasks,
      attempts: AttemptRepository(db),
      memories: MemoryRepository(db),
      conversations: conversations,
      materials: MaterialRepository(db),
      runtime: testRuntime(policy: () => policy),
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );
    final probability = await tasks.createGoal(title: '概率论期末');
    final linear = await tasks.createGoal(title: '线性代数作业');
    Future<String> record(String goalId, String text) async {
      final id = await conversations.create(goalId: goalId);
      await conversations.append(id, role: MessageRole.user, content: text);
      return id;
    }

    final probabilityRecord = await record(probability, '独立性在概率论里的含义');
    final probabilityPeer = await record(probability, '另一个概率论记录');
    await conversations.append(
      probabilityPeer,
      role: MessageRole.user,
      content: '独立性在概率论里的另一处说明',
    );
    final linearRecord = await record(linear, '独立性在向量组里的含义');

    final context = await service.load(
      ContextRequest(
        goalId: probability,
        query: '独立性',
        conversationId: probabilityRecord,
      ),
    );
    final seen = context.relatedRecords
        .map((record) => record.conversationId)
        .toSet();
    expect(seen, contains(probabilityPeer));
    expect(seen, isNot(contains(linearRecord)));
  });

  test('首页活动卡给出待开始事项', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final now = DateTime(2026, 11, 7, 9);
    final policy = TimePolicy(clock: () => now);
    final service = ContextService(
      tasks: tasks,
      attempts: AttemptRepository(db),
      memories: MemoryRepository(db),
      conversations: ConversationRepository(db),
      materials: MaterialRepository(db),
      runtime: testRuntime(policy: () => policy),
    );
    await tasks.createItem(title: '整理笔记', estimatedMinutes: 25);

    final activity = await service.loadActivity();

    expect(activity.pending!.title, '整理笔记');
    expect(activity.pending!.estimatedMinutes, 25);
  });
}

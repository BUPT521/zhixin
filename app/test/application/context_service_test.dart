import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/evidence_service.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/models/source_excerpt.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/search_terms.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

import 'package:zhixin/data/db/sql.dart';

void main() {
  test('回答上下文只做一次检索，材料页、较早讨论与作答一起取五条左右', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db);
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

  test('重试接续页与检索结果重合时，优先保留上轮页序再裁剪新命中', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final materials = MaterialRepository(db);
    final service = ContextService(
      tasks: tasks,
      attempts: AttemptRepository(db),
      memories: MemoryRepository(db),
      conversations: ConversationRepository(db),
      materials: materials,
      runtime: testRuntime(),
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );
    final goal = await tasks.createGoal(title: '代数');
    final material = await materials.create(title: '讲义', goalId: goal);
    for (var page = 1; page <= maxContextMaterialHits + 1; page++) {
      await materials.addPage(
        materialId: material,
        pageNo: page,
        content: page <= 2 ? '矩阵运算例题 $page' : '附录 $page',
      );
    }
    final fresh = await service.load(ContextRequest(goalId: goal, query: '矩阵'));
    expect(fresh.materialHits, hasLength(2));
    final reused = [
      fresh.materialHits.last.pageKey,
      for (var page = 3; page <= maxContextMaterialHits + 1; page++)
        (material, page),
    ];
    final retried = await service.load(
      ContextRequest(goalId: goal, query: '矩阵', reusedPageKeys: reused),
    );
    expect(retried.materialHits.map((hit) => hit.pageKey), reused);
  });

  test('同一道题答过多次时，每次尝试都进入当前题目的最近作答', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db);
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
    final questions = QuestionRepository(db);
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
    final questions = QuestionRepository(db);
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
        content: '${'旧结论不一定成立。' * 28}条件概率和独立性有什么区别',
      );
      return id;
    }

    final current = await conversation('当前讨论');
    final other = await conversation('另一条无归属讨论');
    final material = await materials.create(title: '概率论讲义');
    await materials.addPage(
      materialId: material,
      pageNo: 1,
      content: '${'先前的章节。' * 28}条件概率 P(A|B)=P(AB)/P(B)。',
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
    final selected = <String, SourceExcerpt>{};
    for (final id in [
      EvidenceId.message(otherMessage).value,
      EvidenceId.materialPage(material, 1).value,
    ]) {
      final hit = (await EvidenceRepository(db).currentByIdentity(id))!;
      final excerpt = searchSnippet(hit.text, ['条件概率'], literal: true);
      selected[id] = SourceExcerpt.capture(hit, excerpt: excerpt)!;
    }
    final brought = await service.load(
      ContextRequest(
        query: '矩阵的秩怎么求',
        conversationId: current,
        selectedSources: selected,
      ),
    );
    expect(brought.evidence.map((hit) => hit.identity), selected.keys);
    expect(brought.evidence.first.location.conversationId, other);
    expect(brought.evidence.first.snippet, contains('条件概率'));
    expect(brought.evidence.last.location.materialId, material);
    expect(brought.evidence.last.location.pageNo, 1);
    expect(brought.evidence.last.snippet, contains('P(A|B)'));
    expect(brought.materialHits, isEmpty);
    expect(await brought.sourceSearch!('条件概率', 5), isEmpty);
    // 单独指定完整来源时，原有的按页阅读权限仍然有效。
    final full = await service.load(
      ContextRequest(
        query: '矩阵的秩怎么求',
        conversationId: current,
        selectedSources: {for (final id in selected.keys) id: null},
      ),
    );
    expect(full.relatedRecords.single.conversationId, other);
    expect(full.materialHits.single.pageKey, (material, 1));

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
    await tasks.createItem(title: '整理笔记');

    final activity = await service.loadActivity();

    expect(activity.todoItems.single.title, '整理笔记');
  });

  test('普通提问不读取待办，提示词里也不列出事项', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final now = DateTime(2026, 11, 7, 20);
    final policy = TimePolicy(clock: () => now);
    final service = ContextService(
      tasks: tasks,
      attempts: AttemptRepository(db),
      memories: MemoryRepository(db),
      conversations: ConversationRepository(db),
      materials: MaterialRepository(db),
      runtime: testRuntime(policy: () => policy),
    );
    await tasks.createItem(title: '整理笔记');
    await tasks.createItem(title: '重做第 8 题', startAt: DateTime(2026, 11, 8, 9));

    final context = await service.load(
      ContextRequest(mode: BuddyMode.chat, query: '什么是条件概率'),
    );

    // 问定义用不到待办：这次不查事项，提示词也不写成“没有待办”。
    expect(context.openItems, isNull);
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, isNot(contains('当前未完成的待办事项')));
    expect(prompt, isNot(contains('整理笔记')));
  });

  test('安排类问题读取未完成事项，开始时间与标题一起进入提示词', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final now = DateTime(2026, 11, 7, 20);
    final policy = TimePolicy(clock: () => now);
    final service = ContextService(
      tasks: tasks,
      attempts: AttemptRepository(db),
      memories: MemoryRepository(db),
      conversations: ConversationRepository(db),
      materials: MaterialRepository(db),
      runtime: testRuntime(policy: () => policy),
    );
    await tasks.createItem(title: '整理笔记');
    await tasks.createItem(title: '重做第 8 题', startAt: DateTime(2026, 11, 8, 9));
    await tasks.createItem(title: '写总结', startAt: DateTime(2026, 11, 7, 23));
    await tasks.createItem(title: '上周的旧任务', status: PlanItemStatus.done);

    final context = await service.load(
      ContextRequest(mode: BuddyMode.chat, query: '今晚只有二十分钟，先复习什么'),
    );

    expect(context.openItems!.map((item) => item.title), [
      '写总结',
      '重做第 8 题',
      '整理笔记',
    ], reason: '按开始时间排序，没有日期的排在后面，已完成的不进入');
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, contains('当前未完成的待办事项'));
    expect(prompt, contains('重做第 8 题'));
    expect(
      prompt,
      contains('开始时间：${formatDateTime(DateTime(2026, 11, 8, 9))}'),
    );
    expect(prompt, isNot(contains('上周的旧任务')));
  });

  test('同一道题作答很多次时只带回最近五条', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final clock = MutableTestClock(DateTime(2026, 11, 7, 20));
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db, clock: clock.call);
    final conversations = ConversationRepository(db, clock: clock.call);
    final policy = TimePolicy(clock: clock.call);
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
    final questionId = await questions.create(
      conversationId: convId,
      stem: '求条件概率',
    );
    for (var index = 1; index <= 8; index++) {
      final attempt = await attempts.ensureOpen(questionId);
      await attempts.submit(
        attempt.id,
        answerText: '第 $index 次',
        isCorrect: index.isEven,
      );
      clock.advance(const Duration(minutes: 1));
    }
    final question = (await questions.byId(questionId))!;

    final context = await service.load(
      ContextRequest(
        mode: BuddyMode.chat,
        question: question,
        query: '这道题后来怎么样',
      ),
    );

    expect(context.recentAttempts, hasLength(maxContextRecentAttempts));
    expect(context.recentAttempts.map((entry) => entry.attempt.answerText), [
      '第 8 次',
      '第 7 次',
      '第 6 次',
      '第 5 次',
      '第 4 次',
    ], reason: '更早的作答不再整段读进提示词，需要时由 get_attempts 按需取');
  });

  test('往次作答带回求助消息档位，帮助条件与判定一起进入提示词', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final clock = MutableTestClock(DateTime(2026, 11, 7, 20));
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db, clock: clock.call);
    final conversations = ConversationRepository(db, clock: clock.call);
    final policy = TimePolicy(clock: clock.call);
    final service = ContextService(
      tasks: tasks,
      attempts: attempts,
      questions: questions,
      memories: MemoryRepository(db),
      conversations: conversations,
      materials: MaterialRepository(db),
      runtime: testRuntime(policy: () => policy),
    );
    final questionId = await questions.create(stem: '求条件概率');

    // 第一次作答先要了提示与分步讲解，仍然答错。
    final first = await attempts.ensureOpen(questionId);
    final thread = await conversations.create(
      title: '求条件概率',
      attemptId: first.id,
    );
    await conversations.append(
      thread,
      role: MessageRole.user,
      content: '先给一点提示',
    );
    await conversations.append(
      thread,
      role: MessageRole.assistant,
      helpKind: MessageHelpKind.hint,
      content: '先想条件概率的定义',
    );
    await conversations.append(
      thread,
      role: MessageRole.assistant,
      helpKind: MessageHelpKind.explain,
      content: '分步讲解：先求交集，再除以条件事件',
    );
    await attempts.markUsedHint(first.id);
    await attempts.submit(first.id, answerText: '第一次答错', isCorrect: false);
    clock.advance(const Duration(days: 1));

    // 第二次只记录做对，应用无法判断用户是否看过其他解法。
    final second = await attempts.ensureOpen(questionId);
    await attempts.submit(second.id, answerText: '', isCorrect: true);
    final question = (await questions.byId(questionId))!;

    final context = await service.load(
      ContextRequest(
        mode: BuddyMode.chat,
        question: question,
        query: '后来有没有独立做对',
      ),
    );

    final entries = {
      for (final entry in context.recentAttempts)
        entry.attempt.answerText: entry,
    };
    expect(entries['第一次答错']!.attempt.usedHint, isTrue);
    expect(entries['第一次答错']!.helpKinds, [
      MessageHelpKind.hint,
      MessageHelpKind.explain,
    ]);
    expect(entries['']!.attempt.usedHint, isFalse);
    expect(entries['']!.helpKinds, isEmpty);

    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, contains('同题近期提交记录（只读）'));
    expect(prompt, contains('答对；应用内无提示或讲解记录'));
    expect(prompt, isNot(contains('独立做对；')));
    expect(prompt, contains('应用内求助记录：提示 1 次、分步讲解 1 次'));
  });

  test('模型上下文的标签只取最近使用的二十个，按更新时间倒序', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final now = DateTime(2026, 11, 7, 20);
    final policy = TimePolicy(clock: () => now);
    final service = ContextService(
      tasks: tasks,
      attempts: AttemptRepository(db),
      memories: MemoryRepository(db),
      conversations: ConversationRepository(db),
      materials: MaterialRepository(db),
      runtime: testRuntime(policy: () => policy),
    );
    for (var index = 0; index < 25; index++) {
      await tasks.createGoal(title: '细标签 $index', pinned: false);
    }

    final context = await service.load(const ContextRequest(query: ''));

    expect(context.availableTags, hasLength(maxContextTagNames));
    expect(context.availableTags, contains('细标签 24'));
    expect(context.availableTags, isNot(contains('细标签 0')));
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, contains('最近用过的标签'));
    expect(prompt, contains('细标签 24'));
    expect(prompt, isNot(contains('细标签 0\n')));
  });

  test('get_attempts 按取证范围鉴权，拒绝跨标签与无关题目的作答查询', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db);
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
    final qA = await questions.create(goalId: goalA, stem: '概率题');
    final qB = await questions.create(goalId: goalB, stem: '线代题');
    final qUnassigned = await questions.create(stem: '无归属题');
    for (final qId in [qA, qB, qUnassigned]) {
      final attempt = await attempts.ensureOpen(qId);
      await attempts.submit(attempt.id, answerText: '答-$qId', isCorrect: true);
    }
    final questionA = (await questions.byId(qA))!;

    final scoped = await service.load(
      ContextRequest(goalId: goalA, question: questionA),
    );
    expect(await scoped.questionAttemptsLookup!(qA), hasLength(1));
    expect(await scoped.questionAttemptsLookup!(qUnassigned), hasLength(1));
    expect(await scoped.questionAttemptsLookup!(qB), isEmpty);

    final brought = await service.load(
      ContextRequest(
        goalId: goalA,
        question: questionA,
        selectedSources: {EvidenceId.question(qB).value: null},
      ),
    );
    expect(await brought.questionAttemptsLookup!(qB), hasLength(1));

    final untagged = await service.load(const ContextRequest());
    expect(await untagged.questionAttemptsLookup!(qB), isEmpty);
  });

  test('无归属求助的 materialPageLookup 不放行带标签材料的相邻页', () async {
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
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );

    final goalB = await tasks.createGoal(title: '线性代数');
    final taggedMat = await materials.create(title: '线代讲义', goalId: goalB);
    await materials.addPage(materialId: taggedMat, pageNo: 1, content: '第 1 页');
    await materials.addPage(materialId: taggedMat, pageNo: 2, content: '第 2 页');
    final untaggedMat = await materials.create(title: '散页笔记');
    await materials.addPage(
      materialId: untaggedMat,
      pageNo: 1,
      content: '散页第 1 页',
    );
    await materials.addPage(
      materialId: untaggedMat,
      pageNo: 2,
      content: '散页第 2 页',
    );

    final untaggedChat = await service.load(
      ContextRequest(
        selectedSources: {EvidenceId.materialPage(taggedMat, 1).value: null},
      ),
    );
    expect(await untaggedChat.materialPageLookup!(taggedMat, 2), isNull);
    expect(await untaggedChat.materialPageLookup!(untaggedMat, 2), isNotNull);

    final attachedChat = await service.load(
      ContextRequest(materialId: taggedMat, pageNo: 1),
    );
    expect(await attachedChat.materialPageLookup!(taggedMat, 2), isNotNull);
  });
}

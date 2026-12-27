import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/cross_session_service.dart';
import 'package:zhixin/application/evidence_service.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/models/question.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 从实际数据库取证，再按模型能够发起的请求补读，核对三条路径的范围。
void main() {
  test('题目页只追溯本题，同标签同题干不能授权其他作答或自由讨论', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db);
    final attempts = AttemptRepository(db);
    final threads = ConversationRepository(db);
    final materials = MaterialRepository(db);
    final memories = MemoryRepository(db);
    final repository = EvidenceRepository(db);
    final crossSession = CrossSessionService(repository: repository);
    final service = ContextService(
      tasks: tasks,
      attempts: attempts,
      questions: questions,
      memories: memories,
      conversations: threads,
      materials: materials,
      runtime: testRuntime(),
      evidence: EvidenceService(
        repository: repository,
        crossSession: crossSession,
      ),
    );
    final tag = await tasks.createGoal(title: '代数');
    await tasks.createGoal(title: '英语口语备考');
    await memories.create(content: '讲解时说明适用条件', isPinned: true);
    final material = await materials.create(title: '分式', goalId: tag);
    await materials.addPage(
      materialId: material,
      pageNo: 1,
      content: '约分应保留定义域',
    );

    Future<({String question, String attempt, String message})> prepare(
      String label,
    ) async {
      final question = await questions.create(goalId: tag, stem: '约分');
      final attempt = await attempts.ensureOpen(question);
      final thread = await threads.create(title: '求助', attemptId: attempt.id);
      final message = await threads.append(
        thread,
        role: MessageRole.assistant,
        helpKind: MessageHelpKind.hint,
        content: '约分$label提示',
      );
      await attempts.submit(
        attempt.id,
        answerText: '约分$label作答',
        isCorrect: false,
      );
      await attempts.setModelAssessment(
        attempt.id,
        result: AttemptModelResult.partial,
        feedback: '约分$label评语',
      );
      return (question: question, attempt: attempt.id, message: message.id);
    }

    final active = await prepare('本题');
    final other = await prepare('另一题');
    final free = await threads.create(title: '自由讨论', goalId: tag);
    final explicit = await threads.append(
      free,
      role: MessageRole.user,
      content: '约分原话',
    );
    await threads.append(
      free,
      role: MessageRole.assistant,
      content: '约分讨论中的解释',
    );
    final question = (await questions.byId(active.question))!;
    final scope = EvidenceScope.answer(questionId: question.id, goalId: tag);
    final summary = await crossSession.resolve(
      query: '上次我做对了吗',
      scope: scope,
      now: DateTime.now(),
      stem: question.storedStem,
    );
    expect(summary.attempts.map((row) => row.attempt.id), [active.attempt]);
    for (final id in [
      EvidenceId.question(other.question),
      EvidenceId.attempt(other.attempt),
      EvidenceId.message(other.message),
      EvidenceId.message(explicit.id),
    ]) {
      final hit = (await repository.currentByIdentity(id.value))!;
      expect(await repository.inScope(hit, scope), isFalse, reason: id.value);
    }

    for (final mode in [BuddyMode.hint, BuddyMode.explain, BuddyMode.grade]) {
      final context = await service.load(
        ContextRequest(mode: mode, question: question, query: '约分'),
      );
      final prompt = buildBuddySystemPrompt(context);
      expect(prompt, contains('约分本题提示'));
      expect(prompt, contains('约分应保留定义域'));
      expect(prompt, contains('讲解时说明适用条件'));
      for (final forbidden in ['另一题', '约分原话', '讨论中的解释', '英语口语备考']) {
        expect(prompt, isNot(contains(forbidden)), reason: mode.value);
      }
      expect(await context.questionAttemptsLookup!(other.question), isEmpty);
      final tools = BuddyTurnTools(context);
      final sources = await _read(tools, searchSourcesTool, {'query': '约分'});
      expect(sources, contains('约分本题提示'));
      expect(sources, contains('约分应保留定义域'));
      expect(sources, isNot(contains('另一题')));
      expect(sources, isNot(contains('约分原话')));
      expect(sources, isNot(contains('讨论中的解释')));
      final wrong = await _read(tools, getAttemptsTool, {
        'question_id': other.question,
      });
      expect(wrong, isNot(contains('另一题')));
      expect(wrong, isNot(contains(other.attempt)));
      final history = await _read(tools, getAttemptsTool, {});
      expect(history, contains('约分本题作答'));
    }

    final discussion = await service.load(
      ContextRequest(
        query: '新问题',
        selectedSources: {EvidenceId.message(explicit.id).value: null},
      ),
    );
    expect(discussion.relatedRecords.single.content, '约分原话');
    final sources = await _read(BuddyTurnTools(discussion), searchSourcesTool, {
      'query': '约分',
    });
    expect(sources, contains('约分原话'));
    expect(sources, isNot(contains('讨论中的解释')));
    expect(sources, isNot(contains('另一题')));

    // 单独选中一次提交不等于授权了整道题、求助线程或同标签的其他提交。
    final selected = EvidenceId.attempt(active.attempt).value;
    final oneAnswer = await service.load(
      ContextRequest(query: '约分', selectedSources: {selected: null}),
    );
    final excerpts = await _read(BuddyTurnTools(oneAnswer), searchSourcesTool, {
      'query': '约分',
    });
    for (final text in [buildBuddySystemPrompt(oneAnswer), excerpts]) {
      expect(text, contains(selected));
      expect(text, contains('【用户作答】约分本题作答'));
      expect(text, contains('【搭子反馈】约分本题评语'));
      expect(text, isNot(contains('约分本题提示')));
      expect(text, isNot(contains('约分原话')));
      expect(text, isNot(contains('另一题')));
    }
  });

  test('旧上下文不能按编号或关键词读取换库后的记忆和作答', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var epoch = 1;
    final attempts = AttemptRepository(db);
    final questions = QuestionRepository(db);
    final memories = MemoryRepository(db);
    final service = ContextService(
      tasks: TaskRepository(db),
      attempts: attempts,
      questions: questions,
      memories: memories,
      conversations: ConversationRepository(db),
      materials: MaterialRepository(db),
      runtime: testRuntime(dataEpoch: () => epoch),
    );
    final id = await questions.create(stem: '解题条件');
    final request = ContextRequest(question: await questions.load(id));
    final old = await service.load(request);
    epoch++;
    final memory = await memories.create(content: '分式练习的偏好');
    final attempt = await attempts.ensureOpen(id);
    await attempts.submit(attempt.id, answerText: '分式练习的答案');
    final current = await service.load(request);
    for (final context in [old, current]) {
      final tools = BuddyTurnTools(context);
      final expected = identical(context, old)
          ? isNot(contains('分式练习'))
          : contains('分式练习');
      expect(
        await _read(tools, searchMemoriesTool, {'query': '分式练习'}),
        expected,
      );
      expect(await _read(tools, searchMemoriesTool, {'id': memory}), expected);
      expect(
        await _read(tools, getAttemptsTool, {'question_id': id}),
        expected,
      );
      expect(
        await context.sourcesCurrent!(
          tools.sources(history: const [], imageHashes: const []),
        ),
        identical(context, current),
      );
    }
  });

  test('无标签时整份附件可检索和核对第三页，单页只允许原页与相邻页', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var epoch = 1;
    final materials = MaterialRepository(db);
    final service = ContextService(
      tasks: TaskRepository(db),
      attempts: AttemptRepository(db),
      memories: MemoryRepository(db),
      conversations: ConversationRepository(db),
      materials: materials,
      runtime: testRuntime(dataEpoch: () => epoch),
      evidence: EvidenceService(repository: EvidenceRepository(db)),
    );
    Future<String> file(String title, String detail) async {
      final id = await materials.create(title: title);
      for (final (i, text) in ['绪论原文', '邻页原文', '条件概率$detail'].indexed) {
        await materials.addPage(materialId: id, pageNo: i + 1, content: text);
      }
      return id;
    }

    final id = await file('选中的讲义', '附录原文');
    final other = await file('未选的讲义', '其他文件原文');
    final request = ContextRequest(query: '条件概率', attachedMaterialIds: {id});
    final context = await service.load(request);
    expect(context.materialHits.single.pageNo, 3);
    expect(
      buildBuddySystemPrompt(context),
      allOf(
        contains('附录原文'),
        isNot(contains('绪论原文')),
        isNot(contains('其他文件原文')),
      ),
    );

    Future<String> search(BuddyTurnTools tools) =>
        _read(tools, searchSourcesTool, {'query': '条件概率'});
    Future<String> page(BuddyTurnTools tools, String fileId, int pageNo) =>
        _read(tools, readMaterialPageTool, {
          'material_id': fileId,
          'page_no': pageNo,
        });
    final general = await service.load(
      ContextRequest(query: '解释文末的概念', attachedMaterialIds: {id}),
    );
    expect(general.materialHits, isEmpty);
    final tools = BuddyTurnTools(general);
    expect(
      await search(tools),
      allOf(contains('附录原文'), isNot(contains('其他文件原文'))),
    );
    expect(await page(tools, id, 3), contains('附录原文'));
    expect(await page(tools, other, 3), isNot(contains('其他文件原文')));

    final single = await service.load(
      ContextRequest(
        query: '条件概率',
        selectedSources: {EvidenceId.materialPage(id, 1).value: null},
      ),
    );
    expect(single.attachedMaterials, isEmpty);
    expect(single.materialHits.single.pageNo, 1);
    final limited = BuddyTurnTools(single);
    expect(await page(limited, id, 2), contains('邻页原文'));
    expect(await page(limited, id, 3), isNot(contains('附录原文')));
    expect(await search(limited), isNot(contains('附录原文')));

    epoch++;
    expect(await search(tools), isNot(contains('附录原文')));
    expect(await page(tools, id, 3), isNot(contains('附录原文')));
    final beforeRemoval = BuddyTurnTools(await service.load(request));
    await materials.delete(id);
    expect(await page(beforeRemoval, id, 3), isNot(contains('附录原文')));
    expect(await search(beforeRemoval), isNot(contains('附录原文')));
    final afterRemoval = await service.load(request);
    expect(afterRemoval.attachedMaterials, isEmpty);
    expect(afterRemoval.materialHits, isEmpty);
  });
}

Future<String> _read(
  BuddyTurnTools tools,
  String name,
  Map<String, Object> arguments,
) async {
  final budget = LlmRequestBudget(timeout: const Duration(seconds: 3));
  final calls = tools.registry.prepare([
    LlmToolCall(id: name, name: name, arguments: jsonEncode(arguments)),
  ], budget);
  final batch = await tools.registry.execute(
    calls,
    budget,
    extraResultTokens: 0,
  );
  return jsonEncode(batch.outcomes.single.result.content);
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/agent_tools.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';

LlmToolCall call(String name, Object? arguments) => LlmToolCall(
  id: '',
  name: name,
  // 模型按代码调用：参数写成接口里的 input 条目，JSON 文本在 text 里。
  arguments: jsonEncode({
    'input': [
      {
        'type': 'input_text',
        'text': arguments is String ? arguments : jsonEncode(arguments),
      },
    ],
  }),
);

BuddyTurnTools _tools(BuddyMode mode) => BuddyTurnTools(
  BuddyContext(
    now: DateTime(2026, 11, 6),
    mode: mode,
    memories: const [
      Memory(id: 'memory-1', kind: MemoryKind.semantic, content: '先看例子'),
    ],
    memorySearch: (query, limit) async => const [],
  ),
);

Future<BuddyReply> _runTools({
  required String text,
  required BuddyMode mode,
  required List<LlmToolCall> calls,
  String userMessage = '',
  List<Memory> memories = const [],
  MemorySearch? memorySearch,
}) => _runOn(
  BuddyTurnTools(
    BuddyContext(
      now: DateTime(2026, 11, 6),
      mode: mode,
      memories: memories,
      memorySearch: memorySearch,
    ),
    userMessage: userMessage,
  ),
  text: text,
  calls: calls,
);

Future<BuddyReply> _runOn(
  BuddyTurnTools tools, {
  required String text,
  required List<LlmToolCall> calls,
}) async {
  final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
  final prepared = tools.registry.prepare(calls, budget);
  await tools.registry.execute(prepared, budget, extraResultTokens: 0);
  return tools.finish(text);
}

/// 执行一次工具调用并读回工具结果本身，用于检查预算与候选内容。
Future<AgentToolResult> _exec(BuddyTurnTools tools, LlmToolCall call) async {
  final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
  final prepared = tools.registry.prepare([call], budget);
  final batch = await tools.registry.execute(
    prepared,
    budget,
    extraResultTokens: 0,
  );
  return batch.outcomes.single.result;
}

void main() {
  test('正文与工具调用一起解析成记忆、建议与引用', () async {
    final reply = await _runTools(
      text: '先检查这一步。',
      mode: BuddyMode.chat,
      userMessage: '记住：本周晚上只有半小时',
      calls: [
        call(addMemoryTool, {
          'kind': 'semantic',
          'content': '本周晚上只有半小时',
          'valid_until': null,
          'source': 'user',
          'quote': '本周晚上只有半小时',
        }),
        call(proposeNextStepsTool, {
          'steps': [
            {
              'title': '重做第 8 题',
              'action': '不看答案',
              'end_condition': '写出放缩依据',
              'minutes': 20,
            },
          ],
        }),
        call(proposeCitationsTool, {
          'citations': [
            {'material_id': 'mat-1', 'page_no': 3, 'quote': '原文逐字摘录'},
          ],
        }),
      ],
    );

    expect(reply.text, '先检查这一步。');
    expect(reply.memories.single.kind, MemoryKind.semantic);
    expect(reply.memories.single.source, MemorySource.user);
    expect(reply.nextSteps.single.title, '重做第 8 题');
    expect(reply.nextSteps.single.minutes, 20);
    expect(reply.citations.single.pageNo, 3);
  });

  test('没有工具调用时整段都是正文', () async {
    final reply = await _runTools(
      text: '先看定义，再回到这一步。',
      mode: BuddyMode.chat,
      calls: const [],
    );
    expect(reply.text, '先看定义，再回到这一步。');
    expect(reply.memories, isEmpty);
    expect(reply.nextSteps, isEmpty);
    expect(reply.citations, isEmpty);
  });

  test('工具参数损坏时只丢那一条，正文照常返回', () async {
    final reply = await _runTools(
      text: '先做第一题。',
      mode: BuddyMode.chat,
      calls: const [
        LlmToolCall(
          id: 'broken',
          name: proposeNextStepsTool,
          arguments: '{"steps": [{"title":',
        ),
      ],
    );
    expect(reply.text, '先做第一题。');
    expect(reply.nextSteps, isEmpty);
  });

  test('未知工具忽略，坏条目丢掉、好的保留', () async {
    final reply = await _runTools(
      text: '好。',
      mode: BuddyMode.chat,
      calls: [
        call('unknown_tool', {'x': 1}),
        call(proposeCitationsTool, {
          'citations': [
            {'material_id': 'x'},
            {'material_id': 'mat-1', 'page_no': 2, 'quote': '原文'},
          ],
        }),
        call(proposeNextStepsTool, {
          'steps': [
            {'title': ''},
            {'title': '读定义'},
          ],
        }),
      ],
    );
    expect(reply.citations.single.pageNo, 2);
    expect(reply.nextSteps.single.title, '读定义');
  });

  test('工具给的类别照三类解析，认不出的类别与无效判断被丢掉', () async {
    final reply = await _runTools(
      text: '好。',
      mode: BuddyMode.check,
      calls: [
        call(addMemoryTool, {
          'kind': 'preference',
          'content': '旧四类标签不再接受',
          'source': 'inferred',
        }),
        call(addMemoryTool, {
          'kind': 'procedural',
          'content': '讲到矩阵时先给 2 阶例子',
          'source': 'inferred',
        }),
        call(proposeAssessmentTool, {'result': '掌握'}),
      ],
    );
    // 旧四类取值不在工具声明的枚举里，那一次调用不合法；合法类别原样解析。
    expect(reply.memories.map((draft) => draft.content), ['讲到矩阵时先给 2 阶例子']);
    expect(reply.memories.single.kind, MemoryKind.procedural);
    expect(reply.assessment, isNull);
  });

  test('只有工具调用没有正文时拒绝，系统学习除外', () async {
    await expectLater(
      _runTools(
        text: '',
        mode: BuddyMode.chat,
        calls: [
          call(proposeNextStepsTool, {'steps': []}),
        ],
      ),
      throwsFormatException,
    );

    final plan = await _runTools(
      text: '',
      mode: BuddyMode.plan,
      calls: [
        call(proposeStudyStepsTool, {
          'steps': [
            {'title': '读第 1–2 页', 'page_from': 1, 'page_to': 2},
          ],
        }),
      ],
    );
    expect(plan.text, isEmpty);
    expect(plan.studySteps.single.title, '读第 1–2 页');
  });

  test('系统学习没有步骤时按格式错误处理', () async {
    await expectLater(
      _runTools(text: '', mode: BuddyMode.plan, calls: const []),
      throwsFormatException,
    );
  });

  test('同一步多次调用同名工具时合并，条数按上限截断', () async {
    final reply = await _runTools(
      text: '做这几步。',
      mode: BuddyMode.chat,
      calls: [
        call(proposeNextStepsTool, {
          'steps': [
            {'title': '第一步'},
            {'title': '第二步'},
          ],
        }),
        call(proposeNextStepsTool, {
          'steps': [
            {'title': '第三步'},
            {'title': '第四步'},
          ],
        }),
      ],
    );
    expect(reply.nextSteps.map((step) => step.title), ['第一步', '第二步', '第三步']);
  });

  test('按请求类型裁剪工具：普通问答带建议，检查只有判断，学习只有步骤', () async {
    const memoryTools = [
      addMemoryTool,
      updateMemoryTool,
      deleteMemoryTool,
      searchMemoryTool,
    ];
    expect(
      _tools(BuddyMode.chat).registry.schemas.map((tool) => tool.name),
      containsAll([...memoryTools, proposeNextStepsTool, proposeCitationsTool]),
    );
    expect(
      _tools(BuddyMode.chat).registry.schemas.map((tool) => tool.name),
      isNot(contains(proposeStudyStepsTool)),
    );
    expect(
      _tools(BuddyMode.hint).registry.schemas.map((tool) => tool.name),
      memoryTools,
    );
    expect(
      _tools(BuddyMode.check).registry.schemas.map((tool) => tool.name),
      containsAll([...memoryTools, proposeAssessmentTool]),
    );
    expect(_tools(BuddyMode.plan).registry.schemas.map((tool) => tool.name), [
      proposeStudyStepsTool,
    ]);
    expect(_tools(BuddyMode.plan).registry.requiredTool, proposeStudyStepsTool);
    expect(_tools(BuddyMode.chat).registry.requiredTool, isNull);
  });

  test('上下文里带上记忆、题目与同时有效的目标', () async {
    final context = BuddyContext(
      now: DateTime(2026, 11, 6, 20),
      goals: const [
        LearningGoal(id: 'goal-1', title: '概率论期末'),
        LearningGoal(id: 'goal-2', title: '线性代数作业'),
      ],
      memories: const [
        Memory(
          id: 'memory-1',
          kind: MemoryKind.episodic,
          content: '放缩方向不确定',
          status: MemoryStatus.active,
        ),
      ],
      mode: BuddyMode.hint,
    );
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, contains('放缩方向不确定'));
    expect(prompt, contains('只给一个提示'));
    expect(prompt, contains('概率论期末'));
    expect(prompt, contains('线性代数作业'));
    expect(prompt, contains('本次讨论归属：没有归属（正常回答）'));
    expect(prompt, contains('工具'));
    expect(prompt, isNot(contains('next_steps')));
    expect(prompt, isNot(contains('已接受的学习事项')));
  });

  test('同一道题以前的困难单独列出，不混在记忆里', () async {
    final context = BuddyContext(
      now: DateTime(2026, 11, 7, 20),
      mode: BuddyMode.hint,
      question: const Question(id: 'conv-1', stem: '求极限'),
      priorFeedback: [
        Attempt(
          id: 'attempt-1',
          conversationId: 'conv-1',
          feedback: '放缩方向还不确定',
          submittedAt: DateTime(2026, 11, 6, 20),
        ),
      ],
    );
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, contains('这道题以前留下的困难'));
    expect(prompt, contains('放缩方向还不确定'));
  });

  test('安排上下文带上优先顺序与预计用时', () async {
    final prompt = buildBuddySystemPrompt(
      BuddyContext(
        now: DateTime(2026, 11, 7, 20),
        mode: BuddyMode.plan,
        openItems: [
          PlanItem(
            id: 'item-1',
            title: '重做第 8 题',
            dueAt: DateTime(2026, 11, 8, 9),
            estMinutes: 45,
            priority: 2,
          ),
          PlanItem(id: 'item-2', title: '整理笔记', priority: 1),
          PlanItem(id: 'item-3', title: '随便看看'),
        ],
      ),
    );
    // 排先后要用的两项依据都进提示词；没有填写的不写成 0 分钟或普通优先。
    expect(prompt, contains('；优先：最高优先'));
    expect(prompt, contains('；优先：优先'));
    expect(prompt, contains('；预计用时：45 分钟'));
    expect(prompt, contains('重做第 8 题'));
    expect(prompt, contains('随便看看'));
    expect(prompt, isNot(contains('预计用时：0 分钟')));
    expect(prompt, isNot(contains('；优先：普通')));
  });

  test('提示词按请求类型说明工具用途，不再写数据块', () async {
    final chat = buildBuddySystemPrompt(
      BuddyContext(now: DateTime(2026, 11, 7, 20), mode: BuddyMode.chat),
    );
    expect(chat, contains('next_steps'));
    expect(chat, contains('citations'));
    expect(chat, isNot(contains('study_steps')));
    expect(chat, isNot(contains('zhixin')));
    expect(chat, isNot(contains('代码块')));

    final plan = buildBuddySystemPrompt(
      BuddyContext(now: DateTime(2026, 11, 7, 20), mode: BuddyMode.plan),
    );
    expect(plan, contains('学习步骤'));
    expect(plan, contains('已接受的学习事项'));
    expect(plan, isNot(contains('next_steps')));
    expect(plan, isNot(contains('学习判断')));

    final check = buildBuddySystemPrompt(
      BuddyContext(now: DateTime(2026, 11, 7, 20), mode: BuddyMode.check),
    );
    expect(check, contains('学习判断'));
    expect(check, isNot(contains('学习步骤')));
    expect(check, isNot(contains('next_steps')));
    expect(plan, isNot(contains('时间块')));
  });

  test('讨论明确选择目标时，提示里写清归属', () async {
    final context = BuddyContext(
      now: DateTime(2026, 11, 6, 20),
      goal: const LearningGoal(id: 'goal-1', title: '概率论期末'),
      goals: const [LearningGoal(id: 'goal-1', title: '概率论期末')],
    );
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, contains('本次讨论归属：概率论期末'));
    expect('概率论期末'.allMatches(prompt), hasLength(1));
    expect(prompt, isNot(contains('本次讨论归属：没有归属')));
  });

  test('材料页带编号，模型引用时不用猜材料 id', () async {
    final context = BuddyContext(
      now: DateTime(2026, 11, 6, 20),
      material: const Material(id: 'mat-1', title: '概率论讲义'),
      materialPage: const MaterialPage(
        id: 'page-1',
        materialId: 'mat-1',
        pageNo: 2,
        content: '条件概率 P(A|B)=P(AB)/P(B)。',
      ),
      materialHits: const [
        MaterialHit(
          materialId: 'mat-2',
          materialTitle: '线性代数笔记',
          pageNo: 1,
          content: '矩阵的秩是行向量组的极大线性无关组的向量个数。',
        ),
      ],
    );
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, contains('material_id=mat-1 《概率论讲义》第 2 页'));
    expect(prompt, contains('material_id=mat-2 《线性代数笔记》第 1 页'));
  });

  test('材料按材料编号与页码去重，系统学习引用已经带入的原文', () async {
    const selected = MaterialPage(
      id: 'page-1',
      materialId: 'mat-1',
      pageNo: 2,
      content: '指定页原文',
    );
    const other = MaterialPage(
      id: 'page-2',
      materialId: 'mat-1',
      pageNo: 3,
      content: '另一页原文',
    );
    final context = BuddyContext(
      now: DateTime(2026, 11, 7),
      mode: BuddyMode.plan,
      material: const Material(id: 'mat-1', title: '讲义'),
      materialPage: selected,
      outlinePages: const [selected, selected, other, other],
      materialHits: const [
        MaterialHit(
          materialId: 'mat-1',
          materialTitle: '讲义',
          pageNo: 2,
          content: '重复的检索摘录',
        ),
        MaterialHit(
          materialId: 'mat-2',
          materialTitle: '其他讲义',
          pageNo: 2,
          content: '另一份材料的同页码',
        ),
      ],
    );
    final prompt = buildBuddySystemPrompt(context);
    expect('指定页原文'.allMatches(prompt), hasLength(1));
    expect('另一页原文'.allMatches(prompt), hasLength(1));
    expect(prompt, contains('原文见本次材料'));
    expect(prompt, contains('另一份材料的同页码'));
    expect(prompt, isNot(contains('重复的检索摘录')));
  });

  test('长记忆按总字数预算进入提示词，不再单条截到 200 字', () {
    final long = '细' * 1000;
    final prompt = buildBuddySystemPrompt(
      BuddyContext(
        now: DateTime(2026, 11, 7),
        memories: [
          Memory(id: 'memory-1', kind: MemoryKind.semantic, content: long),
        ],
      ),
    );
    expect(prompt, contains(long), reason: '1000 字的记忆在总预算内完整进入');
  });

  test('预算放不下的记忆整条不带，不截半条送进提示词', () {
    final first = '甲' * (memoryPromptBudgetChars - 2);
    final prompt = buildBuddySystemPrompt(
      BuddyContext(
        now: DateTime(2026, 11, 7),
        memories: [
          Memory(id: 'memory-1', kind: MemoryKind.semantic, content: first),
          Memory(id: 'memory-2', kind: MemoryKind.semantic, content: '乙' * 40),
        ],
      ),
    );
    expect(prompt, contains(first), reason: '前一条在预算内，完整进入');
    expect(prompt, isNot(contains('乙')), reason: '后一条放不下时整条留在本机');
  });

  test('模型给出的有效期必须在将来且不超过十年', () async {
    // 上下文里的当前时间是 2026-11-06。
    final expired = await _exec(
      _tools(BuddyMode.chat),
      call(addMemoryTool, {
        'kind': 'semantic',
        'content': '这条已经过期',
        'source': 'inferred',
        'valid_until': '2020-01-01 00:00:00',
      }),
    );
    expect(expired.errorCode, 'invalid_args');
    expect(expired.content, contains('晚于当前时间'));

    final tooFar = await _exec(
      _tools(BuddyMode.chat),
      call(addMemoryTool, {
        'kind': 'semantic',
        'content': '这条太远了',
        'source': 'inferred',
        'valid_until': '9999-01-01 00:00:00',
      }),
    );
    expect(tooFar.errorCode, 'invalid_args');
    expect(tooFar.content, contains('十年'));

    final accepted = await _exec(
      _tools(BuddyMode.chat),
      call(addMemoryTool, {
        'kind': 'semantic',
        'content': '本周晚上只有半小时',
        'source': 'inferred',
        'valid_until': '2026-11-20 00:00:00',
      }),
    );
    expect(accepted.errorCode, isNull);
  });

  test('修改与删除只接受本轮看过的记忆编号', () async {
    const memories = [
      Memory(id: 'memory-1', kind: MemoryKind.semantic, content: '原来的一条'),
    ];
    final edited = await _runTools(
      text: '好。',
      mode: BuddyMode.chat,
      memories: memories,
      calls: [
        call(updateMemoryTool, {
          'memory_id': 'm1',
          'content': '改后的一条',
          'source': 'inferred',
        }),
      ],
    );
    expect(edited.memories.single.action, MemoryCardAction.update);
    expect(edited.memories.single.targetId, 'memory-1');
    expect(edited.memories.single.previousContent, '原来的一条');

    final unseen = await _runTools(
      text: '好。',
      mode: BuddyMode.chat,
      memories: memories,
      calls: [
        call(updateMemoryTool, {
          'memory_id': 'm2',
          'content': '看不到的条目',
          'source': 'inferred',
        }),
        call(deleteMemoryTool, {'memory_id': 'm3', 'source': 'inferred'}),
      ],
    );
    expect(unseen.memories, isEmpty, reason: '没有看过的编号不能改也不能删');
  });

  test('声称用户明说时必须核对到原话，核对不到按推断处理', () async {
    final missed = await _runTools(
      text: '好。',
      mode: BuddyMode.chat,
      userMessage: '今天有点累',
      calls: [
        call(addMemoryTool, {
          'kind': 'semantic',
          'content': '晚上只能学半小时',
          'source': 'user',
          'quote': '晚上只能学半小时',
        }),
      ],
    );
    expect(missed.memories.single.source, MemorySource.inferred);

    final matched = await _runTools(
      text: '好。',
      mode: BuddyMode.chat,
      userMessage: '记住：晚上只能学半小时',
      calls: [
        call(addMemoryTool, {
          'kind': 'semantic',
          'content': '晚上只能学半小时',
          'source': 'user',
          'quote': '晚上只能学半小时',
        }),
      ],
    );
    expect(matched.memories.single.source, MemorySource.user);
  });

  test('写入前先返回没看过的相似候选，第二次新增才暂存', () async {
    const existing = Memory(
      id: 'memory-1',
      kind: MemoryKind.semantic,
      content: '喜欢先看例子，再看定义',
    );
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        memories: const [],
        memorySearch: (query, limit) async => const [existing],
      ),
    );
    final first = await _runOn(
      tools,
      text: '好。',
      calls: [
        call(addMemoryTool, {
          'kind': 'semantic',
          'content': '喜欢先看例子',
          'source': 'inferred',
        }),
      ],
    );
    expect(first.memories, isEmpty, reason: '有没看过的相似条目时先不写入');

    final second = await _runOn(
      tools,
      text: '好。',
      calls: [
        call(addMemoryTool, {
          'kind': 'semantic',
          'content': '喜欢先看例子',
          'source': 'inferred',
        }),
      ],
    );
    expect(second.memories.single.content, '喜欢先看例子');
  });

  test('读取预算充足时可以继续搜索不同记忆', () async {
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        memorySearch: (query, limit) async => [
          Memory(id: query, kind: MemoryKind.procedural, content: query),
        ],
      ),
    );
    for (final query in ['甲', '乙', '丙', '丁']) {
      final result = await _exec(
        tools,
        call(searchMemoryTool, {'query': query}),
      );
      expect(result.madeProgress, isTrue);
    }
  });

  test('主动搜索按字数预算截断，读到的编号可以接着改', () async {
    final memories = [
      for (var index = 0; index < 5; index++)
        Memory(
          id: 'memory-$index',
          kind: MemoryKind.procedural,
          content: '长' * 1500,
        ),
    ];
    final read = <String>[];
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        memorySearch: (query, limit) async =>
            memories.take(limit).toList(growable: false),
        onMemoryRead: (memory) => read.add(memory.id),
      ),
    );
    final searched = await _exec(tools, call(searchMemoryTool, {'query': '长'}));
    expect(searched.errorCode, isNull);
    final body = searched.content as Map;
    final results = body['results'] as List;
    expect(results, hasLength(2), reason: '4000 字预算放不下三条 1500 字的记忆');
    expect(body['note'], isNotNull);
    expect(read, ['memory-0', 'memory-1'], reason: '只有真正读出的条目才记使用');

    // 搜索结果进入本轮已看过的集合，返回的编号可以直接拿去修改。
    final code = (results.first as Map)['id'] as String;
    final updated = await _runOn(
      tools,
      text: '好。',
      calls: [
        call(updateMemoryTool, {
          'memory_id': code,
          'content': '改后的做法',
          'source': 'inferred',
        }),
      ],
    );
    expect(updated.memories.single.action, MemoryCardAction.update);
    expect(updated.memories.single.targetId, 'memory-0');
  });
}

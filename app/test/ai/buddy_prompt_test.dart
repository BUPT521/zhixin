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
  arguments: arguments is String ? arguments : jsonEncode(arguments),
);

BuddyTurnTools _tools(
  BuddyMode mode, {
  Question? question,
  Attempt? attempt,
  QuestionAttemptsLookup? questionAttemptsLookup,
}) => BuddyTurnTools(
  BuddyContext(
    now: DateTime(2026, 11, 6),
    mode: mode,
    question: question,
    attempt: attempt,
    memories: const [Memory(id: 'memory-1', content: '先看例子', isPinned: true)],
    memorySearch: (query, limit) async => const [],
    questionAttemptsLookup:
        questionAttemptsLookup ??
        (questionId, {int limit = 5}) async => const [],
  ),
);

Future<BuddyReply> _runTools({
  required String text,
  required BuddyMode mode,
  required List<LlmToolCall> calls,
  String userMessage = '',
  List<Memory> memories = const [],
  MemorySearch? memorySearch,
  Question? question,
  Attempt? attempt,
}) => _runOn(
  BuddyTurnTools(
    BuddyContext(
      now: DateTime(2026, 11, 6),
      mode: mode,
      memories: memories,
      question: question,
      attempt: attempt,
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

Future<AgentToolResult> _exec(
  BuddyTurnTools tools,
  LlmToolCall toolCall,
) async {
  final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
  final prepared = tools.registry.prepare([toolCall], budget);
  final batch = await tools.registry.execute(
    prepared,
    budget,
    extraResultTokens: 0,
  );
  return batch.outcomes.single.result;
}

void main() {
  test('正文与扁平工具调用一起解析成记忆、题目与引用', () async {
    final reply = await _runTools(
      text: '先检查这一步。',
      mode: BuddyMode.chat,
      userMessage: '记住：本周晚上只有半小时',
      calls: [
        call(updateMemoryTool, {
          'op': 'add',
          'content': '本周晚上只有半小时',
          'is_pinned': true,
          'valid_until': null,
        }),
        call(proposeQuestionsTool, {
          'items': [
            {
              'stem': '已知数列极限，证明收敛',
              'suggested_tags': ['数列极限'],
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
    expect(reply.memories.single.content, '本周晚上只有半小时');
    expect(reply.memories.single.isPinned, isTrue);
    expect(reply.memories.single.source, MemorySource.inferred);
    expect(reply.questionProposals.single.stem, '已知数列极限，证明收敛');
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
    expect(reply.citations, isEmpty);
  });

  test('工具参数损坏时只丢那一条，正文照常返回', () async {
    final reply = await _runTools(
      text: '先做第一题。',
      mode: BuddyMode.chat,
      calls: const [
        LlmToolCall(
          id: 'broken',
          name: proposeCitationsTool,
          arguments: '{"citations": [{"material_id":',
        ),
      ],
    );
    expect(reply.text, '先做第一题。');
    expect(reply.citations, isEmpty);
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
          ],
        }),
        call(proposeCitationsTool, {
          'citations': [
            {'material_id': 'mat-1', 'page_no': 2, 'quote': '原文'},
          ],
        }),
      ],
    );
    expect(reply.citations.single.pageNo, 2);
  });

  test('只有工具调用没有正文时拒绝', () async {
    await expectLater(
      _runTools(
        text: '',
        mode: BuddyMode.chat,
        calls: [
          call(proposeCitationsTool, {'citations': []}),
        ],
      ),
      throwsFormatException,
    );
  });

  test('引用提案先去除材料编号两端的空白再按材料、页码和原文去重', () async {
    final reply = await _runTools(
      text: '见材料原文。',
      mode: BuddyMode.chat,
      calls: [
        call(proposeCitationsTool, {
          'citations': [
            {'material_id': ' mat-1\n', 'page_no': 2, 'quote': '原文'},
            {'material_id': 'mat-1', 'page_no': 2, 'quote': '原文'},
            {'material_id': ' mat-2 ', 'page_no': 2, 'quote': '原文'},
          ],
        }),
      ],
    );
    expect(reply.citations.map((draft) => draft.materialId), [
      'mat-1',
      'mat-2',
    ]);
  });

  test('同一步多次调用同名工具时合并，条数按上限截断', () async {
    final reply = await _runTools(
      text: '做这几步。',
      mode: BuddyMode.chat,
      calls: [
        call(proposeCitationsTool, {
          'citations': [
            {'material_id': 'mat-1', 'page_no': 1, 'quote': '一'},
            {'material_id': 'mat-1', 'page_no': 2, 'quote': '二'},
            {'material_id': 'mat-1', 'page_no': 3, 'quote': '三'},
          ],
        }),
        call(proposeCitationsTool, {
          'citations': [
            {'material_id': 'mat-1', 'page_no': 4, 'quote': '四'},
            {'material_id': 'mat-1', 'page_no': 5, 'quote': '五'},
            {'material_id': 'mat-1', 'page_no': 6, 'quote': '六'},
          ],
        }),
      ],
    );
    expect(reply.citations.map((citation) => citation.quote), [
      '一',
      '二',
      '三',
      '四',
      '五',
    ]);
  });

  test('按请求类型裁剪工具：普通讨论带题目与建议，批改模式开放 grade_attempt', () async {
    expect(
      _tools(BuddyMode.chat).registry.schemas.map((tool) => tool.name),
      containsAll([
        searchMemoriesTool,
        updateMemoryTool,
        proposeQuestionsTool,
        proposeCitationsTool,
        getAttemptsTool,
      ]),
    );
    expect(
      _tools(BuddyMode.chat).registry.schemas.map((tool) => tool.name),
      isNot(contains(gradeAttemptTool)),
    );
    expect(
      _tools(BuddyMode.hint).registry.schemas.map((tool) => tool.name),
      containsAll([
        searchMemoriesTool,
        updateMemoryTool,
        proposeCitationsTool,
        getAttemptsTool,
      ]),
    );
    expect(
      _tools(
        BuddyMode.grade,
        attempt: const Attempt(id: 'a-1', questionId: 'q-1', answerText: '1'),
      ).registry.schemas.map((tool) => tool.name),
      contains(gradeAttemptTool),
    );
  });

  test('讨论可以参考其他目标，题目求助保留有效记忆并省略无关目标', () {
    BuddyContext context(BuddyMode mode) => BuddyContext(
      now: DateTime(2026, 11, 6, 20),
      goals: const [
        Tag(id: 'goal-1', title: '概率论期末'),
        Tag(id: 'goal-2', title: '线性代数作业'),
      ],
      memories: const [Memory(id: 'memory-1', content: '放缩方向不确定')],
      mode: mode,
    );
    final prompt = buildBuddySystemPrompt(context(BuddyMode.chat));
    expect(prompt, contains('放缩方向不确定'));
    expect(prompt, contains('概率论期末'));
    expect(prompt, contains('线性代数作业'));
    expect(prompt, contains('本次标签：没有标签（正常回答）'));
    expect(prompt, contains('工具'));
    for (final mode in [BuddyMode.hint, BuddyMode.explain, BuddyMode.grade]) {
      final scoped = buildBuddySystemPrompt(context(mode));
      expect(scoped, contains('放缩方向不确定'));
      expect(scoped, isNot(contains('概率论期末')));
      expect(scoped, isNot(contains('线性代数作业')));
    }
  });

  test('安排上下文带上优先顺序与开始时间', () async {
    final prompt = buildBuddySystemPrompt(
      BuddyContext(
        now: DateTime(2026, 11, 7, 20),
        mode: BuddyMode.chat,
        openItems: [
          PlanItem(
            id: 'item-1',
            title: '重做第 8 题',
            startAt: DateTime(2026, 11, 8, 9),
          ),
          const PlanItem(id: 'item-2', title: '整理笔记'),
          const PlanItem(id: 'item-3', title: '随便看看'),
          PlanItem(id: 'item-4', title: '背单词', startAt: DateTime(2026, 11, 8)),
        ],
      ),
    );
    expect(prompt, contains('重做第 8 题；开始时间：'));
    expect(prompt, contains('背单词；开始时间：2026-11-08\n'));
    expect(prompt, isNot(contains('item-1')));
    expect(prompt, isNot(contains('重做第 8 题；截止：')));
    expect(prompt, contains('随便看看'));
  });

  test('讨论明确选择目标时，提示里写清归属', () async {
    final context = BuddyContext(
      now: DateTime(2026, 11, 6, 20),
      goal: const Tag(id: 'goal-1', title: '概率论期末'),
      goals: const [Tag(id: 'goal-1', title: '概率论期末')],
    );
    final prompt = buildBuddySystemPrompt(context);
    expect(prompt, contains('本次标签：概率论期末'));
    expect('概率论期末'.allMatches(prompt), hasLength(1));
    expect(prompt, isNot(contains('本次标签：没有标签')));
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

  test('题目提案的材料与页码只在成对给出时采用', () async {
    const material = Material(id: 'mat-current', title: '当前讲义');
    const page = MaterialPage(
      id: 'page-current',
      materialId: 'mat-current',
      pageNo: 2,
      content: '当前页',
    );
    Future<QuestionProposalDraft> propose(
      Map<String, Object?> arguments,
    ) async {
      final tools = BuddyTurnTools(
        BuddyContext(
          now: DateTime(2026, 11, 6),
          mode: BuddyMode.chat,
          material: material,
          materialPage: page,
        ),
      );
      final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
      await tools.registry.execute(
        tools.registry.prepare([
          LlmToolCall(
            id: 'call-proposal',
            name: proposeQuestionsTool,
            arguments: jsonEncode({
              'items': [arguments],
            }),
          ),
        ], budget),
        budget,
        extraResultTokens: 0,
      );
      return tools.finish('题目提案').questionProposals.single;
    }

    // 只给材料：不拿当前页的页码去配另一份材料。
    final materialOnly = await propose({
      'stem': '只给材料的题',
      'material_id': 'mat-other',
    });
    expect(materialOnly.materialId, 'mat-current');
    expect(materialOnly.pageNo, 2);

    // 只给页码：不拿当前材料去配另一份材料的页码。
    final pageOnly = await propose({'stem': '只给页码的题', 'page_no': 7});
    expect(pageOnly.materialId, 'mat-current');
    expect(pageOnly.pageNo, 2);

    final paired = await propose({
      'stem': '成对的题',
      'material_id': 'mat-other',
      'page_no': 3,
    });
    expect(paired.materialId, 'mat-other');
    expect(paired.pageNo, 3);
  });

  test('propose_questions 按 image_indices 绑定本轮图片且批量保留合法项', () async {
    Future<(AgentToolResult, BuddyReply?)> run(
      List<Map<String, Object?>> items, {
      List<String> turnImages = const ['hash-0', 'hash-1'],
    }) async {
      final tools = BuddyTurnTools(
        BuddyContext(
          now: DateTime(2026, 11, 6),
          mode: BuddyMode.chat,
          currentTurnImageHashes: turnImages,
        ),
      );
      final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
      final batch = await tools.registry.execute(
        tools.registry.prepare([
          LlmToolCall(
            id: 'call-proposal-images',
            name: proposeQuestionsTool,
            arguments: jsonEncode({'items': items}),
          ),
        ], budget),
        budget,
        extraResultTokens: 0,
      );
      final result = batch.outcomes.single.result;
      return (result, result.errorCode == null ? tools.finish('题目提案') : null);
    }

    final (omittedResult, omittedReply) = await run([
      {'stem': '缺省图片的题'},
    ]);
    expect(omittedResult.errorCode, isNull);
    expect(omittedReply!.questionProposals.single.imageHashes, isEmpty);

    final (selectedResult, selectedReply) = await run([
      {
        'title': '含参函数的单调性',
        'stem': '第二张图的题',
        'image_indices': [1, 1],
      },
    ]);
    expect(selectedResult.errorCode, isNull);
    expect(selectedReply!.questionProposals.single.title, '含参函数的单调性');
    expect(selectedReply.questionProposals.single.imageHashes, ['hash-1']);

    final (emptyResult, emptyReply) = await run([
      {'stem': '无图题', 'image_indices': <int>[]},
    ]);
    expect(emptyResult.errorCode, isNull);
    expect(emptyReply!.questionProposals.single.imageHashes, isEmpty);

    final (partialResult, partialReply) = await run([
      {
        'stem': '越界题',
        'image_indices': [2],
      },
      {
        'stem': '合法题',
        'image_indices': [0],
      },
    ]);
    expect(partialResult.errorCode, isNull);
    expect(partialReply!.questionProposals, hasLength(1));
    expect(partialReply.questionProposals.single.stem, '合法题');
    expect(partialReply.questionProposals.single.imageHashes, ['hash-0']);

    final (outOfRangeResult, _) = await run([
      {
        'stem': '越界题',
        'image_indices': [2],
      },
    ]);
    expect(outOfRangeResult.errorCode, 'invalid_args');

    final (noImagesResult, _) = await run([
      {
        'stem': '本轮无图却指定索引',
        'image_indices': [0],
      },
    ], turnImages: const []);
    expect(noImagesResult.errorCode, 'invalid_args');

    final prompt = buildBuddyPrompt(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        mode: BuddyMode.chat,
        currentTurnImageHashes: const ['hash-0', 'hash-1'],
      ),
    );
    expect(prompt.instructions, isNot(contains('image_indices')));
    expect(prompt.turn, contains('2 张图片'));
    expect(prompt.turn, contains('0 至 1'));
  });

  test('长记忆按总字数预算进入提示词，预算放不下时整条留在本机', () {
    final long = '细' * 1000;
    final fit = buildBuddySystemPrompt(
      BuddyContext(
        now: DateTime(2026, 11, 7),
        memories: [Memory(id: 'memory-1', content: long)],
      ),
    );
    expect(fit, contains(long));

    final first = '甲' * (memoryPromptBudgetChars - 2);
    final overflow = buildBuddySystemPrompt(
      BuddyContext(
        now: DateTime(2026, 11, 7),
        memories: [
          Memory(id: 'memory-1', content: first),
          Memory(id: 'memory-2', content: '乙' * 40),
        ],
      ),
    );
    expect(overflow, contains(first));
    expect(overflow, isNot(contains('乙')));
  });

  test('模型给出的有效期必须在将来且不超过十年', () async {
    final expired = await _exec(
      _tools(BuddyMode.chat),
      call(updateMemoryTool, {
        'op': 'add',
        'content': '这条已经过期',
        'valid_until': '2020-01-01 00:00:00',
      }),
    );
    expect(expired.errorCode, 'invalid_args');

    final tooFar = await _exec(
      _tools(BuddyMode.chat),
      call(updateMemoryTool, {
        'op': 'add',
        'content': '这条太远了',
        'valid_until': '9999-01-01 00:00:00',
      }),
    );
    expect(tooFar.errorCode, 'invalid_args');

    final accepted = await _exec(
      _tools(BuddyMode.chat),
      call(updateMemoryTool, {
        'op': 'add',
        'content': '本周晚上只有半小时',
        'valid_until': '2026-11-20 00:00:00',
      }),
    );
    expect(accepted.errorCode, isNull);
  });

  test('修改与删除只接受本轮看过的记忆编号', () async {
    final memories = [
      const Memory(id: 'blank', content: '  '),
      const Memory(id: 'memory-1', content: '原来的一条'),
      const Memory(id: 'memory-1', content: '重复'),
      Memory(id: 'hidden', content: '字' * memoryPromptBudgetChars),
    ];
    final edited = await _runTools(
      text: '好。',
      mode: BuddyMode.chat,
      memories: memories,
      calls: [
        call(updateMemoryTool, {'op': 'edit', 'id': 'm1', 'content': '改后的一条'}),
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
        call(updateMemoryTool, {'op': 'edit', 'id': 'm2', 'content': '看不到的条目'}),
        call(updateMemoryTool, {'op': 'remove', 'id': 'm3'}),
      ],
    );
    expect(unseen.memories, isEmpty, reason: '没有看过的编号不能改也不能删');
  });

  test('修改记忆时省略字段保留原值，显式 false 与 null 是最终值', () async {
    final memory = Memory(
      id: 'memory-1',
      content: '原来的一条',
      isPinned: true,
      validUntil: DateTime.utc(2030),
    );

    Future<BuddyReply> update(Map<String, Object?> fields) => _runTools(
      text: '好。',
      mode: BuddyMode.chat,
      memories: [memory],
      calls: [
        call(updateMemoryTool, {
          'op': 'edit',
          'id': 'm1',
          'content': '改后的一条',
          ...fields,
        }),
      ],
    );

    final kept = await update(const {});
    expect(kept.memories.single.isPinned, isTrue);
    expect(kept.memories.single.validUntil, DateTime.utc(2030));

    final keptOnNullPin = await update(const {'is_pinned': null});
    expect(keptOnNullPin.memories.single.isPinned, isTrue);
    expect(keptOnNullPin.memories.single.validUntil, DateTime.utc(2030));

    final cleared = await update(const {
      'is_pinned': false,
      'valid_until': null,
    });
    expect(cleared.memories.single.isPinned, isFalse);
    expect(cleared.memories.single.validUntil, isNull);
    expect(cleared.memories.single.previous!.isPinned, isTrue);
    expect(cleared.memories.single.previous!.validUntil, DateTime.utc(2030));
  });

  test('短题和分行大题同批提案，错误仍指向原位置，两种题干按相同内容去重', () async {
    final tools = _tools(BuddyMode.chat);
    final result = await _exec(
      tools,
      call(proposeQuestionsTool, {
        'items': [
          '  求 3 的平方。 ',
          '   ',
          {'stem': '求 3 的平方。'},
          {
            'stem': ['共用条件', '（1）求和', '（2）求积'],
            'reference_solution': ['第一问', '', '  第二问'],
          },
          {
            'stem': '有误',
            'reference_solution': ['答案', 2],
          },
        ],
      }),
    );
    expect(result.content, contains('新增 2 题待确认，重复 1 题，本轮剩余 3 题'));
    expect(result.content, contains('items[1] 不能为空'));
    expect(result.content, contains('items[4].reference_solution[1]'));
    final proposals = tools.finish('请核对。').questionProposals;
    expect(proposals.map((p) => p.stem), ['求 3 的平方。', '共用条件\n（1）求和\n（2）求积']);
    expect(proposals.first.referenceSolution, isEmpty);
    expect(proposals.last.referenceSolution, '第一问\n\n  第二问');
  });

  test('分行题干保留空行和代码缩进，跨图顺序与整段题干的去重规则一致', () async {
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        mode: BuddyMode.chat,
        currentTurnImageHashes: const ['first', 'second'],
      ),
    );
    const lines = [
      '阅读程序。',
      '```py',
      'if ok:',
      '    print(1)',
      '```',
      '',
      '（1）写出输出。',
    ];
    final result = await _exec(
      tools,
      call(proposeQuestionsTool, {
        'items': [
          {
            'stem': lines,
            'image_indices': [1, 0, 1],
          },
          {
            'stem': lines.join('\n'),
            'image_indices': [1, 0],
          },
        ],
      }),
    );
    expect(result.content, contains('新增 1 题待确认，重复 1 题，本轮剩余 4 题'));
    final draft = tools.finish('请核对。').questionProposals.single;
    expect(draft.stem, lines.join('\n'));
    expect(draft.imageHashes, ['second', 'first']);
  });

  test('批次混合结构和图片错误时指出原始下标，只补交错项并提示本轮上限', () async {
    final tools = _tools(BuddyMode.chat);
    Future<AgentToolResult> propose(List<Object> items) =>
        _exec(tools, call(proposeQuestionsTool, {'items': items}));
    final mixed = await propose([
      {
        'stem': [' ', ''],
      },
      {'stem': '有效题'},
      {
        'stem': ['第一行', 2],
      },
      {
        'stem': '图题',
        'image_indices': [0],
      },
      {'stem': '独立题'},
    ]);
    expect(mixed.errorCode, isNull);
    for (final path in [
      'items[0].stem',
      'items[2].stem[1]',
      'items[3].image_indices',
    ]) {
      expect(mixed.content, contains(path));
    }
    expect(mixed.content, contains('本轮剩余 3 题'));
    final fixed = await propose([
      for (final stem in ['甲', '乙', '丙', '丁']) {'stem': stem},
    ]);
    expect(fixed.content, contains('新增 3 题待确认，超限 1 题未提案，本轮剩余 0 题'));
    final again = await propose([
      {'stem': '甲'},
    ]);
    expect(again.madeProgress, isFalse);
    expect(again.content, contains('重复 1 题'));
    expect(tools.finish('请核对。').questionProposals.map((e) => e.stem), [
      '有效题',
      '独立题',
      '甲',
      '乙',
      '丙',
    ]);
  });

  test('无有效题干时整批返回可纠正的原始参数路径', () async {
    final tools = _tools(BuddyMode.chat);
    final result = await _exec(
      tools,
      call(proposeQuestionsTool, {
        'items': [
          {'stem': []},
          {
            'stem': [' ', ''],
          },
          {'stem': '  '},
        ],
      }),
    );
    expect(result.errorCode, 'invalid_args');
    for (var i = 0; i < 3; i++) {
      expect(result.content, contains('items[$i].stem'));
    }
    expect(tools.finish('请补充。').questionProposals, isEmpty);
  });

  test('propose_questions 忽略无效图片索引时返回数量与原因', () async {
    final tools = _tools(BuddyMode.chat);
    final result = await _exec(
      tools,
      call(proposeQuestionsTool, {
        'items': [
          {'stem': '有效题干'},
          {
            'stem': '带坏索引的题干',
            'image_indices': [0],
          },
        ],
      }),
    );
    expect(result.errorCode, isNull);
    expect(result.content, contains('已忽略 1 条无效项'));
    expect(result.content, contains('image_indices'));
    expect(tools.finish('好。').questionProposals, hasLength(1));
  });

  test('system.turn_images 仅在开放 propose_question 的模式下输出', () {
    final chatPrompt = buildBuddySystemPrompt(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        mode: BuddyMode.chat,
        currentTurnImageHashes: const ['hash-1'],
      ),
    );
    final gradePrompt = buildBuddySystemPrompt(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        mode: BuddyMode.grade,
        currentTurnImageHashes: const ['hash-1'],
      ),
    );
    expect(chatPrompt, contains('image_indices'));
    expect(gradePrompt, isNot(contains('image_indices')));
  });

  test('新增记忆直接暂存，不再经工具层回传相似候选多跑一轮', () async {
    const existing = Memory(id: 'memory-1', content: '喜欢先看例子，再看定义');
    var searched = 0;
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        memories: const [],
        memorySearch: (query, limit) async {
          searched++;
          return const [existing];
        },
      ),
    );
    final reply = await _runOn(
      tools,
      text: '好。',
      calls: [
        call(updateMemoryTool, {'op': 'add', 'content': '喜欢先看例子'}),
      ],
    );
    expect(searched, 0);
    expect(reply.memories.single.content, '喜欢先看例子');
    expect(reply.memories.single.source, MemorySource.inferred);
  });

  test('主动搜索按字数预算截断，读到的编号可以接着改', () async {
    final memories = [
      for (var index = 0; index < 5; index++)
        Memory(id: 'memory-$index', content: '长' * 1500),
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
    final searched = await _exec(
      tools,
      call(searchMemoriesTool, {'query': '长'}),
    );
    expect(searched.errorCode, isNull);
    final body = searched.content as Map;
    final results = body['results'] as List;
    expect(results, hasLength(2), reason: '4000 字预算放不下三条 1500 字的记忆');
    expect(body['note'], isNotNull);
    expect(read, ['memory-0', 'memory-1']);

    final code = (results.first as Map)['id'] as String;
    final updated = await _runOn(
      tools,
      text: '好。',
      calls: [
        call(updateMemoryTool, {'op': 'edit', 'id': code, 'content': '改后的做法'}),
      ],
    );
    expect(updated.memories.single.action, MemoryCardAction.update);
    expect(updated.memories.single.targetId, 'memory-0');
  });

  test('读取预算恰好用完时条目仍返回，下一次读取被拒绝', () async {
    final exact = Memory(id: 'exact', content: '字' * memoryReadBudgetChars);
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        memorySearch: (query, limit) async => [exact],
      ),
    );
    final first = await _exec(tools, call(searchMemoriesTool, {'query': '字'}));
    expect(first.errorCode, isNull);
    final body = first.content as Map;
    expect(body['results'] as List, hasLength(1));
    expect(body['budget_left'], 0);

    final again = await _exec(tools, call(searchMemoriesTool, {'query': '字'}));
    expect(again.errorCode, 'read_limit');
  });

  test('主动搜索再次返回本轮已读记忆时降级为 unchanged', () async {
    final memory = const Memory(id: 'memory-1', content: '先看例子再看定义');
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 11, 6),
        memorySearch: (query, limit) async => [memory],
      ),
    );
    final first = await _exec(tools, call(searchMemoriesTool, {'query': '例子'}));
    expect(first.madeProgress, isTrue);

    final repeated = await _exec(
      tools,
      call(searchMemoriesTool, {'query': '例子'}),
    );
    expect(repeated.madeProgress, isFalse);
    expect(repeated.errorCode, isNull);
    expect(repeated.content, contains('已经读过'));
  });
}

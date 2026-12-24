// ADR-0166：`update_memory` 是 EmitTool，不再在工具层回传相似候选多跑一次模型
// 往返；候选查重迁移到应用服务与确认条，工具调用后同一步有正文即可直接结束。

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/agent_loop.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/ai/llm_context_budget.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/question.dart';

const _draft = '本周晚上只有半小时';

Future<AgentTurn> _run(BuddyTurnTools tools, _ScriptedClient client) =>
    AgentLoop(client).run(
      system: '',
      messages: const [LlmMessage(role: 'user', content: '记住：本周晚上只有半小时')],
      tools: tools.registry,
      budget: LlmRequestBudget(timeout: const Duration(seconds: 5)),
      contextBudget: LlmContextBudget(const LlmConfig()),
    );

LlmReply _addReply(String text) => LlmReply(
  text: text,
  toolCalls: [
    LlmToolCall(
      id: 'call_memory',
      name: updateMemoryTool,
      arguments: jsonEncode({'op': 'add', 'content': _draft}),
    ),
  ],
);

void main() {
  test('存在相似记忆时 update_memory 仍直接暂存草案，同一步正文可直接收束', () async {
    var searchCalled = 0;
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 12, 21),
        memorySearch: (query, limit) async {
          searchCalled++;
          return const [Memory(id: 'memory-1', content: '本周晚上只有半小时，周末照旧')];
        },
      ),
    );
    final client = _ScriptedClient([_addReply('我帮你整理成一条记忆建议，确认后再记下。')]);

    final turn = await _run(tools, client);

    expect(client.requests, hasLength(1));
    expect(searchCalled, 0);
    final reply = tools.finish(turn.text);
    expect(reply.memories, hasLength(1));
    expect(reply.memories.single.content, _draft);
    expect(reply.memories.single.source, MemorySource.inferred);
  });

  test('不同 serialGroup 的只读查询并行执行并按原调用顺序回填', () async {
    final sourceStarted = Completer<void>();
    final memoryStarted = Completer<void>();
    final releaseBoth = Completer<void>();
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 12, 21),
        sourceSearch: (query, limit) async {
          if (!sourceStarted.isCompleted) sourceStarted.complete();
          await releaseBoth.future;
          return const [];
        },
        memorySearch: (query, limit) async {
          if (!memoryStarted.isCompleted) memoryStarted.complete();
          await releaseBoth.future;
          return const [Memory(id: 'm-1', content: '喜欢先看例子')];
        },
      ),
    );
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 5));
    final prepared = tools.registry.prepare([
      LlmToolCall(
        id: 'call_sources',
        name: searchSourcesTool,
        arguments: jsonEncode({'query': '极限'}),
      ),
      LlmToolCall(
        id: 'call_memories',
        name: searchMemoriesTool,
        arguments: jsonEncode({'query': '例子'}),
      ),
    ], budget);

    final future = tools.registry.execute(
      prepared,
      budget,
      extraResultTokens: 0,
    );
    await Future.wait([sourceStarted.future, memoryStarted.future]);
    releaseBoth.complete();
    final batch = await future;

    expect(batch.outcomes, hasLength(2));
    expect(batch.outcomes[0].message.toolCallId, 'call_sources');
    expect(batch.outcomes[1].message.toolCallId, 'call_memories');
    expect(batch.outcomes[1].message.content, contains('喜欢先看例子'));
  });

  test('同批记忆提案无效时直接交付已完成的批改和正文', () async {
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 12, 21),
        mode: BuddyMode.grade,
        question: const Question(id: 'q-1', stem: '求极限'),
        attempt: const Attempt(id: 'a-1', questionId: 'q-1', answerText: '1'),
      ),
    );
    final client = _ScriptedClient([
      LlmReply(
        text: '极限为 1，你的作答正确。',
        toolCalls: [
          LlmToolCall(
            id: 'grade',
            name: gradeAttemptTool,
            arguments: jsonEncode({'model_result': 'correct'}),
          ),
          LlmToolCall(
            id: 'memory',
            name: updateMemoryTool,
            arguments: jsonEncode({'op': 'add', 'content': '   '}),
          ),
        ],
      ),
    ]);

    final turn = await _run(tools, client);
    final reply = tools.finish(turn.text);

    expect(client.requests, hasLength(1));
    expect(turn.text, '极限为 1，你的作答正确。');
    expect(reply.gradeResult?.modelResult, AttemptModelResult.correct);
    expect(reply.memories, isEmpty);
  });

  test('EmitTool 出现可恢复错误时把错误交回模型自纠，不丢弃批改结果', () async {
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 12, 21),
        mode: BuddyMode.grade,
        question: const Question(id: 'q-1', stem: '求极限'),
        attempt: const Attempt(id: 'a-1', questionId: 'q-1', answerText: '1'),
      ),
    );
    final client = _ScriptedClient([
      LlmReply(
        text: '先给你结论。',
        toolCalls: [
          LlmToolCall(
            id: 'call_bad_grade',
            name: gradeAttemptTool,
            arguments: jsonEncode({
              'model_result': 'correct',
              'model_basis': '据' * (gradeBasisMaxChars + 1),
            }),
          ),
        ],
      ),
      LlmReply(
        text: '已提交批改。',
        toolCalls: [
          LlmToolCall(
            id: 'call_good_grade',
            name: gradeAttemptTool,
            arguments: jsonEncode({
              'model_result': 'correct',
              'model_basis': '依据洛必达法则核对无误',
            }),
          ),
        ],
      ),
    ]);

    final turn = await _run(tools, client);

    expect(client.requests, hasLength(2));
    expect(
      client.requests[1].last.content,
      contains('invalid_args'),
      reason: '第二轮请求必须携带上一轮 EmitTool 的参数错误',
    );
    final reply = tools.finish(turn.text);
    expect(reply.gradeResult?.modelResult, AttemptModelResult.correct);
    expect(turn.text, '已提交批改。');
    expect(reply.gradeResult?.modelBasis, '依据洛必达法则核对无误');
  });

  test('tool_unavailable 不会触发无意义重试，重复的 EmitTool 错误按停滞收束', () async {
    final unavailableTools = BuddyTurnTools(
      BuddyContext(now: DateTime(2026, 12, 21), mode: BuddyMode.chat),
    );
    final singleTurnClient = _ScriptedClient([
      LlmReply(
        text: '直接回答。',
        toolCalls: [
          LlmToolCall(
            id: 'call_missing',
            name: 'non_existent_tool',
            arguments: '{}',
          ),
        ],
      ),
    ]);
    final singleTurn = await _run(unavailableTools, singleTurnClient);
    expect(singleTurnClient.requests, hasLength(1));
    expect(singleTurn.text, '直接回答。');

    final repeatedTools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 12, 21),
        mode: BuddyMode.grade,
        question: const Question(id: 'q-1', stem: '求极限'),
        attempt: const Attempt(id: 'a-1', questionId: 'q-1', answerText: '1'),
      ),
    );
    final badCall = LlmReply(
      text: '批改中。',
      toolCalls: [
        LlmToolCall(
          id: 'call_bad',
          name: gradeAttemptTool,
          arguments: jsonEncode({
            'model_result': 'correct',
            'model_basis': '据' * (gradeBasisMaxChars + 1),
          }),
        ),
      ],
    );
    final loopClient = _ScriptedClient([
      badCall,
      badCall,
      const LlmReply(text: '收束回答。'),
    ]);
    final loopTurn = await _run(repeatedTools, loopClient);
    expect(loopClient.requests, hasLength(3));
    expect(loopTurn.text, '收束回答。');
  });

  test('上下文不足跳过工具时不把被丢弃的开场白拼进最终回答', () async {
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 12, 21),
        sourceSearch: (query, limit) async => const [],
      ),
    );
    final client = _ScriptedClient([
      LlmReply(
        text: '让我查一下…',
        toolCalls: [
          LlmToolCall(
            id: 'call_search',
            name: searchSourcesTool,
            arguments: jsonEncode({'query': '极限'}),
          ),
        ],
      ),
      const LlmReply(text: '这是最终回答。'),
    ]);

    final turn = await AgentLoop(client).run(
      system: '',
      messages: const [LlmMessage(role: 'user', content: '解释极限')],
      tools: tools.registry,
      budget: LlmRequestBudget(timeout: const Duration(seconds: 5)),
      contextBudget: const _TightContextBudget(),
    );

    expect(client.requests, hasLength(2));
    expect(turn.text, '这是最终回答。');
    expect(turn.text, isNot(contains('让我查一下')));
  });
}

class _TightContextBudget extends LlmContextBudget {
  const _TightContextBudget() : super(const LlmConfig());

  @override
  int get inputLimit => 2600;

  @override
  int get toolHeadroom => 50;

  @override
  int fixedTokens(String system, List<LlmTool> tools) => 0;

  @override
  int messageTokens(LlmMessage message) =>
      message.content.contains('让我查一下') ? 2600 : 10;
}

/// 按脚本逐次返回整段响应，并保留每次收到的消息供断言。
class _ScriptedClient implements LlmClient {
  _ScriptedClient(this.replies);

  final List<LlmReply> replies;
  final List<List<LlmMessage>> requests = [];

  @override
  Future<LlmReply> complete({
    required String system,
    required List<LlmMessage> messages,
    List<LlmTool> tools = const [],
    String? forceTool,
    bool allowToolCalls = true,
    LlmRequestBudget? budget,
  }) async {
    requests.add(messages);
    if (requests.length > replies.length) {
      throw StateError('模型请求超出脚本：第 ${requests.length} 次');
    }
    return replies[requests.length - 1];
  }

  @override
  Stream<LlmDelta> stream({
    required String system,
    required List<LlmMessage> messages,
    List<LlmTool> tools = const [],
    String? forceTool,
    bool allowToolCalls = true,
    LlmCancelToken? cancelToken,
    LlmRequestBudget? budget,
  }) => throw UnimplementedError('本用例只走非流式请求');

  @override
  void dispose() {}
}

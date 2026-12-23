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

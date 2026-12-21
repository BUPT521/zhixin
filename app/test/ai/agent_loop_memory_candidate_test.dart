// AgentLoop 方案 §2.1 末行“需复验”的同一步正文与新增记忆场景。
//
// 循环在执行工具之前判断本步能否随正文结束；`manage_memory` 允许正文先出现，因此
// 新增请求只换回相似候选时，本步不能当成已经完成，必须带着“没有写入”的结果回到
// 模型继续核对。用例覆盖两条路径：候选存在时循环继续且不生成记忆卡；候选不存在、
// 草案真的暂存之后，才允许用本步正文结束并带出一张记忆卡。

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/agent_loop.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/ai/llm_context_budget.dart';
import 'package:zhixin/domain/models/memory.dart';

/// 记忆正文与相似候选的正文不同，工具才会把候选交回模型；相同正文被当成重复。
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
      name: manageMemoryTool,
      arguments: jsonEncode({
        'action': 'add',
        'content': _draft,
        'source': 'user',
      }),
    ),
  ],
);

/// 读回模型在下一轮看到的工具结果：外层是 `AgentToolResult.encoded` 的包装。
Map<String, Object?> _toolResult(List<LlmMessage> messages) {
  final message = messages.lastWhere((entry) => entry.toolCallId != null);
  final wrapper = jsonDecode(message.content) as Map;
  return (wrapper['result'] as Map).cast<String, Object?>();
}

void main() {
  test('新增请求只换回相似候选时，循环继续核对且不生成记忆卡', () async {
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 12, 21),
        memorySearch: (query, limit) async => const [
          Memory(id: 'memory-1', content: '本周晚上只有半小时，周末照旧'),
        ],
      ),
    );
    final client = _ScriptedClient([
      _addReply('已经记下：本周晚上只有半小时。'),
      const LlmReply(text: '已经有一条“本周晚上只有半小时”，要合并还是另记一条？'),
    ]);

    final turn = await _run(tools, client);

    expect(client.requests, hasLength(2), reason: '候选还没确认时不能随同一步正文结束回答');
    final result = _toolResult(client.requests.last);
    expect(result['saved'], isFalse, reason: '候选存在时本次没有写入');
    expect(result['candidates'], isNotEmpty);
    expect(
      turn.text,
      endsWith('已经有一条“本周晚上只有半小时”，要合并还是另记一条？'),
      reason: '继续之后的核对结果才是本轮结论',
    );
    expect(
      tools.finish(turn.text).memories,
      isEmpty,
      reason: '没有实际写入就不生成记忆卡，界面不会显示“已记下”',
    );
  });

  test('候选不存在时直接暂存草案，本步正文可以结束回答', () async {
    final tools = BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 12, 21),
        memorySearch: (query, limit) async => const [],
      ),
    );
    final client = _ScriptedClient([_addReply('已经记下：本周晚上只有半小时。')]);

    final turn = await _run(tools, client);

    expect(client.requests, hasLength(1), reason: '写入之后本步正文已经完整');
    final reply = tools.finish(turn.text);
    expect(reply.memories, hasLength(1));
    expect(reply.memories.single.content, _draft);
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

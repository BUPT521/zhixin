import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/agent_tools.dart';
import 'package:zhixin/ai/buddy_tools.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/rules/time_format.dart';

/// `manage_memory` 按编号读写的完整路径与作答历史：编号只在读到之后才可用，
/// 读到的内容占用同一份读取预算，超过预算的条目留在本机。
void main() {
  BuddyTurnTools tools({
    List<Memory> memories = const [],
    MemorySearch? memorySearch,
    MemoryLookup? memoryLookup,
    MemoryRead? onMemoryRead,
    Question? question,
    Attempt? attempt,
    QuestionAttemptsLookup? questionAttemptsLookup,
  }) {
    return BuddyTurnTools(
      BuddyContext(
        now: DateTime(2026, 11, 6, 9),
        memories: memories,
        question: question,
        attempt: attempt,
        memorySearch: memorySearch,
        memoryLookup: memoryLookup,
        onMemoryRead: onMemoryRead,
        questionAttemptsLookup: questionAttemptsLookup,
      ),
    );
  }

  Future<AgentToolResult> invoke(
    BuddyTurnTools turn,
    String name,
    Map<String, Object?> arguments,
  ) async {
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 2));
    final prepared = turn.registry.prepare([
      LlmToolCall(id: 'call_1', name: name, arguments: jsonEncode(arguments)),
    ], budget);
    final batch = await turn.registry.execute(
      prepared,
      budget,
      extraResultTokens: 0,
    );
    return batch.outcomes.single.result;
  }

  test('作答历史带上提交时间、判定与帮助标记，空答案与空反馈不写进结果', () async {
    final turn = tools(
      questionAttemptsLookup: (questionId, {int limit = 5}) async => [
        Attempt(
          id: 'attempt-1',
          questionId: 'q-1',
          answerText: '  x = 1  ',
          isCorrect: true,
          usedHint: true,
          feedback: '  移项之后符号要相反  ',
          submittedAt: DateTime(2026, 11, 5, 20, 30),
        ),
        const Attempt(id: 'attempt-2', questionId: 'q-1'),
      ],
    );
    final result = await invoke(turn, getAttemptsTool, {
      'question_id': ' q-1 ',
      'limit': 2,
    });
    expect(result.errorCode, isNull);

    final body = result.content as Map;
    expect(body['question_id'], 'q-1');
    final attempts = (body['attempts'] as List).cast<Map<String, Object?>>();
    expect(attempts, hasLength(2));
    expect(
      attempts.first['submitted_at'],
      formatDateTime(DateTime(2026, 11, 5, 20, 30)),
    );
    expect(attempts.first['judgment'], '提示下做对');
    expect(attempts.first['used_hint'], isTrue);
    expect(attempts.first['answer'], 'x = 1');
    expect(attempts.first['feedback'], '移项之后符号要相反');
    expect(attempts.last['submitted_at'], isNull);
    expect(attempts.last['answer'], isNull, reason: '空答案不写这个字段');
    expect(attempts.last['feedback'], isNull, reason: '空反馈不写这个字段');
  });

  test('按编号读取本轮已经看过的记忆时直接返回，不再占用读取预算', () async {
    final read = <String>[];
    final turn = tools(
      memories: const [
        Memory(id: 'memory-1', content: '喜欢先看例子', isPinned: true),
      ],
      onMemoryRead: (memory) => read.add(memory.id),
    );
    final result = await invoke(turn, manageMemoryTool, {
      'action': 'search',
      'memory_id': 'm1',
    });
    expect(result.errorCode, isNull);
    expect(result.madeProgress, isFalse);
    expect(result.continuesTurn, isTrue);
    final body = result.content as Map;
    expect(body['results'], [
      {'id': 'm1', 'is_pinned': true, 'valid': '长期有效', 'content': '喜欢先看例子'},
    ]);
    expect(body['budget_left'], memoryReadBudgetChars);
    expect(body['note'], contains('本轮已经读过'));
    expect(read, isEmpty, reason: '提示词里已有的记忆不算这一轮读过');
  });

  test('按编号读取提示词之外的记忆时才查库，读到的编号可以接着修改', () async {
    const hidden = Memory(id: 'memory-hidden', content: '每周三晚上练半小时');
    final read = <String>[];
    final turn = tools(
      memories: const [Memory(id: 'memory-1', content: '喜欢先看例子')],
      memoryLookup: (id) async => id == 'memory-hidden' ? hidden : null,
      onMemoryRead: (memory) => read.add(memory.id),
    );
    final searched = await invoke(turn, manageMemoryTool, {
      'action': 'search',
      'memory_id': 'memory-hidden',
    });
    expect(searched.errorCode, isNull);
    expect(searched.madeProgress, isTrue);
    final results = (searched.content as Map)['results'] as List;
    expect((results.single as Map)['content'], '每周三晚上练半小时');
    expect((results.single as Map)['id'], 'm2', reason: '编号按本轮读到的顺序给');
    expect(read, ['memory-hidden'], reason: '补读到的记忆要回报给应用层展开');

    final updated = await invoke(turn, manageMemoryTool, {
      'action': 'update',
      'memory_id': 'm2',
      'content': '每周三晚上练半小时，只看例题',
    });
    expect(updated.errorCode, isNull);
    final draft = turn.finish('好。').memories.single;
    expect(draft.action, MemoryCardAction.update);
    expect(draft.targetId, 'memory-hidden');
    expect(draft.previousContent, '每周三晚上练半小时');
    expect(draft.content, '每周三晚上练半小时，只看例题');
  });

  test('按编号读不到这条记忆时按没有找到返回，查库出错也一样', () async {
    final missing = await invoke(
      tools(memoryLookup: (id) async => null),
      manageMemoryTool,
      {'action': 'search', 'memory_id': 'memory-9'},
    );
    expect(missing.errorCode, 'memory_not_found');
    expect(missing.content, '没有找到这条记忆');

    // 没有接入查库时只有提示词里带编号的条目可读，其余编号按没找到处理。
    final noLookup = await invoke(tools(), manageMemoryTool, {
      'action': 'search',
      'memory_id': 'memory-9',
    });
    expect(noLookup.errorCode, 'memory_not_found');

    final broken = await invoke(
      tools(memoryLookup: (id) async => throw const FormatException('数据库不可用')),
      manageMemoryTool,
      {'action': 'search', 'memory_id': 'memory-9'},
    );
    expect(broken.errorCode, 'memory_not_found');
  });

  test('一条记忆超过本轮读取预算时按读取上限拒绝', () async {
    final tooLong = Memory(
      id: 'memory-long',
      content: '长' * (memoryReadBudgetChars + 1),
    );
    final turn = tools(memoryLookup: (id) async => tooLong);
    final result = await invoke(turn, manageMemoryTool, {
      'action': 'search',
      'memory_id': 'memory-long',
    });
    expect(result.errorCode, 'read_limit');
    expect(result.content, '本轮记忆读取已达上限，请根据已有内容回答');
  });

  test('修改记忆时无效或已经过去有效期按参数错误拒绝', () async {
    final turn = tools(
      memories: const [Memory(id: 'memory-1', content: '原来的一条')],
    );
    final malformed = await invoke(turn, manageMemoryTool, {
      'action': 'update',
      'memory_id': 'm1',
      'content': '改后的一条',
      'valid_until': '不是日期',
    });
    expect(malformed.errorCode, 'invalid_args');
    expect(malformed.content, 'valid_until 应为有效日期或 null');

    final expired = await invoke(turn, manageMemoryTool, {
      'action': 'update',
      'memory_id': 'm1',
      'content': '改后的一条',
      'valid_until': '2020-01-01 00:00:00',
    });
    expect(expired.errorCode, 'invalid_args');
    expect(expired.content, '有效期要晚于当前时间');
    expect(turn.finish('好。').memories, isEmpty);
  });

  test('删除本轮看过的记忆时带上原内容、原有效期与来源', () async {
    final turn = tools(
      memories: [
        Memory(
          id: 'memory-1',
          content: '原来的一条',
          isPinned: true,
          validUntil: DateTime.utc(2030),
        ),
      ],
    );
    final result = await invoke(turn, manageMemoryTool, {
      'action': 'delete',
      'memory_id': 'm1',
      'source': 'user',
    });
    expect(result.errorCode, isNull);
    expect(result.madeProgress, isTrue);

    final draft = turn.finish('好。').memories.single;
    expect(draft.action, MemoryCardAction.delete);
    expect(draft.targetId, 'memory-1');
    expect(draft.content, '原来的一条');
    expect(draft.previousContent, '原来的一条');
    expect(draft.isPinned, isTrue);
    expect(draft.validUntil, DateTime.utc(2030));
    expect(draft.source, MemorySource.user);
  });

  test('删除没看过的编号按未读拒绝，删除已经过期的记忆按不可用拒绝', () async {
    final unseen = await invoke(
      tools(
        memories: const [Memory(id: 'memory-1', content: '先看例子')],
      ),
      manageMemoryTool,
      {'action': 'delete', 'memory_id': 'm2'},
    );
    expect(unseen.errorCode, 'memory_not_seen');
    expect(unseen.content, contains('manage_memory(action="search")'));

    final expiredTurn = tools(
      memories: [
        Memory(
          id: 'memory-1',
          content: '过期的一条',
          validUntil: DateTime(2026, 1, 1),
        ),
      ],
    );
    final expired = await invoke(expiredTurn, manageMemoryTool, {
      'action': 'delete',
      'memory_id': 'm1',
    });
    expect(expired.errorCode, 'memory_unavailable');
    expect(expired.content, '这条记忆已经删除或过期');
    expect(expiredTurn.finish('好。').memories, isEmpty);
  });
}

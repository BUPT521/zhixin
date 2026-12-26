import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/agent_tools.dart';
import 'package:zhixin/ai/buddy_tools.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/rules/time_format.dart';

/// `search_memories` 与 `update_memory` 按编号读写的完整路径与作答历史：
/// 编号只在读到之后才可用，读到的内容占用同一份读取预算，写入统一为待确认。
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
        Attempt(
          id: 'attempt-2',
          questionId: 'q-1',
          submittedAt: DateTime(2026, 11, 4),
          isCorrect: false,
          grading: const AttemptGrading(
            result: AttemptModelResult.correct,
            basis: '原批改遗漏符号',
          ),
        ),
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
    expect(attempts.first['judgment'], '答对');
    expect(attempts.first['used_hint'], isTrue);
    expect(attempts.first['answer'], 'x = 1');
    expect(attempts.first['feedback'], '移项之后符号要相反');
    expect(attempts.last['judgment'], '有误');
    expect(attempts.last['used_hint'], isFalse);
    expect(attempts.last['model_result'], 'correct');
    expect(attempts.last['model_basis'], '原批改遗漏符号');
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
    final result = await invoke(turn, searchMemoriesTool, {'id': 'm1'});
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

  test('同轮中途失效或内容变化后，旧编号不能再披露原文或提议修改', () async {
    const original = Memory(id: 'current', content: '原始偏好');
    Memory? current = original;
    final ids = <String>[];
    final turn = tools(
      memories: const [original],
      memoryLookup: (id) async {
        ids.add(id);
        return current;
      },
    );
    final initial = await invoke(turn, searchMemoriesTool, {'id': 'm1'});
    expect(initial.errorCode, isNull);
    expect((initial.content as Map)['budget_left'], memoryReadBudgetChars);
    expect(ids, ['current']);
    for (final value in <Memory?>[
      null,
      Memory(id: 'current', content: '原始偏好', deletedAt: DateTime(2026, 11, 6)),
      original.copyWith(validUntil: DateTime(2026, 11, 6)),
      original.copyWith(content: '刚改过的偏好'),
      const Memory(id: 'other', content: '其他记录'),
    ]) {
      current = value;
      final result = await invoke(turn, searchMemoriesTool, {'id': 'm1'});
      expect(result.errorCode, 'memory_not_found');
      expect(result.content, '没有找到这条记忆');
      for (final op in ['edit', 'remove']) {
        final draft = await invoke(turn, updateMemoryTool, {
          'op': op,
          'id': 'm1',
          if (op == 'edit') 'content': '提议修改',
        });
        expect(draft.errorCode, isNotNull);
      }
    }
    expect(turn.finish('好。').memories, isEmpty);
  });

  test('按编号补读提示词之外的记忆，读到的编号可以接着修改', () async {
    const hidden = Memory(id: 'memory-hidden', content: '每周三晚上练半小时');
    final read = <String>[];
    final turn = tools(
      memories: const [Memory(id: 'memory-1', content: '喜欢先看例子')],
      memoryLookup: (id) async => id == 'memory-hidden' ? hidden : null,
      onMemoryRead: (memory) => read.add(memory.id),
    );
    final searched = await invoke(turn, searchMemoriesTool, {
      'id': 'memory-hidden',
    });
    expect(searched.errorCode, isNull);
    expect(searched.madeProgress, isTrue);
    final results = (searched.content as Map)['results'] as List;
    expect((results.single as Map)['content'], '每周三晚上练半小时');
    expect((results.single as Map)['id'], 'm2', reason: '编号按本轮读到的顺序给');
    expect(read, ['memory-hidden'], reason: '补读到的记忆要回报给应用层展开');

    final updated = await invoke(turn, updateMemoryTool, {
      'op': 'edit',
      'id': 'm2',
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
      searchMemoriesTool,
      {'id': 'memory-9'},
    );
    expect(missing.errorCode, 'memory_not_found');
    expect(missing.content, '没有找到这条记忆');

    final noLookup = await invoke(tools(), searchMemoriesTool, {
      'id': 'memory-9',
    });
    expect(noLookup.errorCode, 'memory_not_found');

    final broken = await invoke(
      tools(memoryLookup: (id) async => throw const FormatException('数据库不可用')),
      searchMemoriesTool,
      {'id': 'memory-9'},
    );
    expect(broken.errorCode, 'memory_not_found');
    final blank = await invoke(
      tools(
        memoryLookup: (id) async => Memory(id: id, content: ' '),
      ),
      searchMemoriesTool,
      {'id': 'memory-9'},
    );
    expect(blank.errorCode, 'memory_not_found');
  });

  test('一条记忆超过本轮读取预算时按读取上限拒绝', () async {
    final tooLong = Memory(
      id: 'memory-long',
      content: '长' * (memoryReadBudgetChars + 1),
    );
    final turn = tools(memoryLookup: (id) async => tooLong);
    final result = await invoke(turn, searchMemoriesTool, {
      'id': 'memory-long',
    });
    expect(result.errorCode, 'read_limit');
    expect(result.content, '本轮记忆读取已达上限，请根据已有内容回答');
  });

  test('修改记忆时无效或已经过去有效期按参数错误拒绝', () async {
    final turn = tools(
      memories: const [Memory(id: 'memory-1', content: '原来的一条')],
    );
    final malformed = await invoke(turn, updateMemoryTool, {
      'op': 'edit',
      'id': 'm1',
      'content': '改后的一条',
      'valid_until': '不是日期',
    });
    expect(malformed.errorCode, 'invalid_args');
    expect(malformed.content, 'valid_until 应为有效日期或 null');

    final expired = await invoke(turn, updateMemoryTool, {
      'op': 'edit',
      'id': 'm1',
      'content': '改后的一条',
      'valid_until': '2020-01-01 00:00:00',
    });
    expect(expired.errorCode, 'invalid_args');
    expect(expired.content, '有效期要晚于当前时间');
    expect(turn.finish('好。').memories, isEmpty);
  });

  test('删除本轮看过的记忆时带上原内容与原有效期，统一为待确认来源', () async {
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
    final result = await invoke(turn, updateMemoryTool, {
      'op': 'remove',
      'id': 'm1',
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
    expect(draft.source, MemorySource.inferred);
  });

  test('未读和过期的记忆都没有可供提案修改的编号', () async {
    final unseen = await invoke(
      tools(
        memories: const [Memory(id: 'memory-1', content: '先看例子')],
      ),
      updateMemoryTool,
      {'op': 'remove', 'id': 'm2'},
    );
    expect(unseen.errorCode, 'memory_not_seen');
    expect(unseen.content, contains('search_memories'));

    final expiredTurn = tools(
      memories: [
        Memory(
          id: 'memory-1',
          content: '过期的一条',
          validUntil: DateTime(2026, 1, 1),
        ),
      ],
    );
    final expired = await invoke(expiredTurn, updateMemoryTool, {
      'op': 'remove',
      'id': 'm1',
    });
    expect(expired.errorCode, 'memory_not_seen');
    expect(expiredTurn.finish('好。').memories, isEmpty);
  });

  test('补读作答只返回指定题目有效提交，重复读取不算新进展', () async {
    final now = DateTime.utc(2026, 11, 4);
    final turn = tools(
      questionAttemptsLookup: (_, {int limit = 5}) async => [
        const Attempt(id: 'draft', questionId: 'q'),
        Attempt(
          id: 'deleted',
          questionId: 'q',
          submittedAt: now,
          deletedAt: now,
        ),
        Attempt(id: 'other', questionId: 'q2', submittedAt: now),
        Attempt(id: 'recent', questionId: 'q', submittedAt: now),
        Attempt(id: 'older', questionId: 'q', submittedAt: now),
      ],
    );
    Future<AgentToolResult> fetch(int limit) =>
        invoke(turn, getAttemptsTool, {'question_id': 'q', 'limit': limit});
    List ids(AgentToolResult batch) =>
        ((batch.content as Map)['attempts'] as List)
            .map((row) => (row as Map)['attempt_id'])
            .toList();
    expect(ids(await fetch(1)), ['recent']);
    expect(ids(await fetch(2)), ['older']);
    expect((await fetch(2)).madeProgress, isFalse);
  });

  test('无效记忆既不返回也不占用工具编号或预算', () async {
    final read = <String>[];
    final now = DateTime(2026, 11, 6, 9);
    final stale = [
      Memory(id: 'expired', content: '过期资料', validUntil: now),
      Memory(id: 'deleted', content: '删除资料', deletedAt: now),
      const Memory(id: 'blank', content: ' '),
    ];
    final turn = tools(
      memories: [
        ...stale,
        const Memory(id: 'shown', content: '本轮条件'),
      ],
      memorySearch: (query, limit) async => [
        ...stale,
        const Memory(id: 'fresh', content: '新条件'),
      ],
      onMemoryRead: (item) => read.add(item.id),
    );
    final result = await invoke(turn, searchMemoriesTool, {'query': '条件'});
    expect(read, ['fresh']);
    final body = result.content as Map;
    expect(body['budget_left'], memoryReadBudgetChars - 3);
    expect(((body['results'] as List).single as Map)['id'], 'm2');
    await invoke(turn, updateMemoryTool, {
      'op': 'edit',
      'id': 'm1',
      'content': '本轮条件得到更正',
    });
    expect(turn.finish('请确认。').memories.single.targetId, 'shown');
  });
}

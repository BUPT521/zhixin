import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/agent_tools.dart';
import 'package:zhixin/ai/llm_client.dart';

/// 本地工具的注册与参数校验：声明与执行共用同一份 JSON Schema，非法值在调用
/// 工具实现之前就被拒绝；整轮预算用完或用户取消后批次不再继续。
void main() {
  LlmTool schemaFor(
    Map<String, Object?> properties, {
    List<String> required = const [],
  }) {
    return LlmTool(
      name: 'write_note',
      description: '写一条笔记',
      parameters: {
        'type': 'object',
        'properties': properties,
        'required': required,
      },
    );
  }

  AgentTool tool(
    LlmTool schema, [
    FutureOr<AgentToolResult> Function(
      ToolArguments arguments,
      int resultTokens,
    )?
    execute,
  ]) {
    return EmitTool(
      schema: schema,
      execute:
          execute ??
          (arguments, _) async =>
              AgentToolResult({'saved': true, 'title': arguments['title']}),
    );
  }

  Future<AgentToolResult> invoke(
    AgentToolSet tools,
    Map<String, Object?> arguments, {
    LlmRequestBudget? budget,
  }) async {
    final request =
        budget ?? LlmRequestBudget(timeout: const Duration(seconds: 5));
    final prepared = tools.prepare([
      LlmToolCall(
        id: 'call_1',
        name: 'write_note',
        arguments: jsonEncode(arguments),
      ),
    ], request);
    final batch = await tools.execute(prepared, request, extraResultTokens: 0);
    return batch.outcomes.single.result;
  }

  test('空批次有额外结果预算时直接返回空结果', () async {
    final batch = await AgentToolSet(const []).execute(
      const [],
      LlmRequestBudget(timeout: const Duration(seconds: 5)),
      extraResultTokens: 100,
    );
    expect(batch.outcomes, isEmpty);
    expect(batch.madeProgress, isFalse);
  });

  test('工具名称不合规或重名时拒绝注册', () {
    expect(
      () => AgentToolSet([
        tool(
          schemaFor(const {
            'title': {'type': 'string'},
          }),
        ),
        tool(
          schemaFor(const {
            'title': {'type': 'string'},
          }),
        ),
      ]),
      throwsArgumentError,
    );
    final invalidName = LlmTool(
      name: '写笔记',
      description: '中文工具名',
      parameters: const {'type': 'object', 'properties': <String, Object?>{}},
    );
    expect(() => AgentToolSet([tool(invalidName)]), throwsArgumentError);
  });

  test('缺少必填字段、类型不符与枚举外取值都按参数错误拒绝并指明字段', () async {
    final tools = AgentToolSet([
      tool(
        schemaFor(
          const {
            'title': {'type': 'string', 'minLength': 1, 'maxLength': 8},
            'mode': {
              'type': 'string',
              'enum': ['append', 'replace'],
            },
            'count': {'type': 'integer', 'minimum': 1, 'maximum': 3},
            'tags': {
              'type': 'array',
              'maxItems': 2,
              'items': {'type': 'string'},
            },
          },
          required: const ['title'],
        ),
      ),
    ]);

    Future<void> rejects(Map<String, Object?> arguments, String detail) async {
      final result = await invoke(tools, arguments);
      expect(result.errorCode, 'invalid_args', reason: '$arguments 应当被拒绝');
      expect(result.content, detail, reason: '$arguments 的说明');
      expect(result.madeProgress, isFalse);
    }

    await rejects(const {'mode': 'append'}, '缺少 title');
    await rejects(const {'title': 3}, 'title 类型错误，应为 string');
    await rejects(const {
      'title': '极限',
      'mode': 'unknown',
    }, 'mode 应为 append、replace 之一');
    await rejects(const {'title': '极限', 'count': 5}, 'count 不能超过 3');
    await rejects(const {'title': '极限', 'count': 0}, 'count 必须大于或等于 1');
    await rejects(const {
      'title': '极限',
      'tags': ['a', 'b', 'c'],
    }, 'tags 最多允许 2 项');
    await rejects(const {'title': '   '}, 'title 不能为空');
    await rejects(const {'title': '一二三四五六七八九'}, 'title 最多允许 8 个字符');

    final accepted = await invoke(tools, const {
      'title': '极限笔记',
      'mode': 'replace',
      'count': 2,
      'tags': ['极限'],
    });
    expect(accepted.errorCode, isNull);
    expect(accepted.content, {'saved': true, 'title': '极限笔记'});
  });

  test('声明了不认识的参数类型时按内部错误抛出', () async {
    final tools = AgentToolSet([
      tool(
        schemaFor(const {
          'when': {'type': 'date'},
        }),
      ),
    ]);
    // StateError 不是业务失败：写错 schema 的是代码本身，不应当成参数错误交给模型。
    await expectLater(
      invoke(tools, const {'when': '2026-11-06'}),
      throwsStateError,
    );
  });

  test('工具执行抛出异常时按执行失败报告，同批其余调用照常完成', () async {
    final tools = AgentToolSet([
      tool(
        LlmTool(
          name: 'write_note',
          description: '写一条笔记',
          parameters: const {
            'type': 'object',
            'properties': <String, Object?>{},
          },
        ),
        (arguments, _) async => throw const FormatException('存储不可用'),
      ),
      tool(
        LlmTool(
          name: 'read_note',
          description: '读一条笔记',
          parameters: const {
            'type': 'object',
            'properties': <String, Object?>{},
          },
        ),
      ),
    ]);
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 5));
    final prepared = tools.prepare([
      LlmToolCall(id: 'call_1', name: 'write_note', arguments: '{}'),
      LlmToolCall(id: 'call_2', name: 'read_note', arguments: '{}'),
    ], budget);
    final batch = await tools.execute(prepared, budget, extraResultTokens: 0);
    expect(batch.outcomes, hasLength(2));
    expect(batch.outcomes.first.result.errorCode, 'execution_failed');
    expect(batch.outcomes.first.result.content, '工具执行失败，请调整参数后重试');
    expect(batch.outcomes.last.result.errorCode, isNull);
  });

  test('整轮预算用完或用户取消后，工具批次在下一步之前就以超时或取消结束', () async {
    final tools = AgentToolSet([
      tool(
        schemaFor(const {
          'title': {'type': 'string'},
        }),
      ),
    ]);

    final cancelled = LlmCancelToken()..cancel();
    final cancelBudget = LlmRequestBudget(
      timeout: const Duration(seconds: 5),
      cancelToken: cancelled,
    );
    await expectLater(
      () => tools.prepare([
        LlmToolCall(id: 'call_1', name: 'write_note', arguments: '{}'),
      ], cancelBudget),
      throwsA(
        isA<LlmException>().having(
          (error) => error.failure,
          'failure',
          LlmFailure.cancelled,
        ),
      ),
    );

    final expired = LlmRequestBudget(timeout: Duration.zero);
    await expectLater(
      () => tools.prepare([
        LlmToolCall(id: 'call_1', name: 'write_note', arguments: '{}'),
      ], expired),
      throwsA(
        isA<LlmException>()
            .having((error) => error.failure, 'failure', LlmFailure.timeout)
            .having((error) => error.detail, 'detail', '超过 0 秒'),
      ),
    );
  });

  test('工具执行时间计入整轮预算，超时后整批不再返回结果', () async {
    final slow = AgentToolSet([
      tool(
        schemaFor(const {
          'title': {'type': 'string'},
        }),
        (arguments, _) async {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          return const AgentToolResult('已写好');
        },
      ),
    ]);
    final budget = LlmRequestBudget(timeout: const Duration(milliseconds: 30));
    final prepared = slow.prepare([
      LlmToolCall(
        id: 'call_1',
        name: 'write_note',
        arguments: '{"title":"极限"}',
      ),
    ], budget);
    await expectLater(
      slow.execute(prepared, budget, extraResultTokens: 0),
      throwsA(
        isA<LlmException>().having(
          (error) => error.failure,
          'failure',
          LlmFailure.timeout,
        ),
      ),
    );
  });

  test('additionalProperties 为 false 时拒绝未声明的参数', () async {
    final tools = AgentToolSet([
      tool(
        LlmTool(
          name: 'write_note',
          description: '写一条笔记',
          parameters: const {
            'type': 'object',
            'properties': {
              'title': {'type': 'string'},
            },
            'required': ['title'],
            'additionalProperties': false,
          },
        ),
      ),
    ]);
    final result = await invoke(tools, const {
      'title': '极限',
      'extra_key': 'unexpected',
    });
    expect(result.errorCode, 'invalid_args');
    expect(result.content, '不支持参数 extra_key');
  });

  test('并发 QueryTool 车道平分 extraResultTokens，避免各自占满剩余预算', () async {
    final seenBudgets = <String, int>{};
    final startedA = Completer<void>();
    final startedB = Completer<void>();
    final release = Completer<void>();
    QueryTool queryTool(String name, Completer<void> started) => QueryTool(
      schema: LlmTool(
        name: name,
        description: name,
        parameters: const {'type': 'object', 'properties': <String, Object?>{}},
      ),
      execute: (arguments, resultTokens) async {
        seenBudgets[name] = resultTokens;
        started.complete();
        await release.future;
        return const AgentToolResult('ok');
      },
    );
    final tools = AgentToolSet([
      queryTool('query_a', startedA),
      queryTool('query_b', startedB),
    ]);
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 5));
    final prepared = tools.prepare([
      LlmToolCall(id: 'call_a', name: 'query_a', arguments: '{}'),
      LlmToolCall(id: 'call_b', name: 'query_b', arguments: '{}'),
    ], budget);
    final run = tools.execute(prepared, budget, extraResultTokens: 1001);
    await Future.wait([startedA.future, startedB.future]);
    release.complete();
    await run;

    // 96 是每个结果预留的包装空间；两路平分 1001 后各得 500。
    expect(seenBudgets['query_a'], 96 + 500);
    expect(seenBudgets['query_b'], 96 + 500);
  });

  test('partialList 忽略无效条目时在返回消息中写明数量与首个原因', () async {
    final tools = AgentToolSet([
      EmitTool(
        partialList: 'items',
        schema: LlmTool(
          name: 'add_items',
          description: '添加条目',
          parameters: const {
            'type': 'object',
            'properties': {
              'items': {
                'type': 'array',
                'minItems': 1,
                'items': {
                  'type': 'object',
                  'properties': {
                    'text': {'type': 'string', 'minLength': 1},
                  },
                  'required': ['text'],
                  'additionalProperties': false,
                },
              },
            },
            'required': ['items'],
            'additionalProperties': false,
          },
        ),
        execute: (arguments, _) => const AgentToolResult('已暂存提案'),
      ),
    ]);
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 5));
    final prepared = tools.prepare([
      LlmToolCall(
        id: 'call_1',
        name: 'add_items',
        arguments: jsonEncode({
          'items': [
            {'text': '有效项'},
            {'text': '  '},
            {'extra': 1},
          ],
        }),
      ),
    ], budget);
    final batch = await tools.execute(prepared, budget, extraResultTokens: 0);
    final result = batch.outcomes.single.result;
    expect(result.errorCode, isNull);
    expect(result.content, '已暂存提案（已忽略 2 条无效项：items[1].text 不能为空）');
  });
}

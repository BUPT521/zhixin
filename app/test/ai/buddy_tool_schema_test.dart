import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/buddy_capabilities.dart';
import 'package:zhixin/ai/buddy_tools.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/material_page_tool.dart';
import 'package:zhixin/ai/prompt_text.dart';
import 'package:zhixin/ai/search_sources_tool.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/question.dart';

class _Contract {
  const _Contract({
    required this.mode,
    required this.toolName,
    required this.arguments,
    required this.signature,
    this.memories = const [],
    this.userMessage = '',
    this.question,
    this.attempt,
  });

  final BuddyMode mode;
  final String toolName;
  final Map<String, Object?> arguments;
  final String Function(BuddyReply reply) signature;
  final List<Memory> memories;
  final String userMessage;
  final Question? question;
  final Attempt? attempt;
}

Future<String> _signature(
  _Contract contract,
  Map<String, Object?> arguments,
) async {
  final tools = _tools(
    contract.mode,
    memories: contract.memories,
    userMessage: contract.userMessage,
    question: contract.question,
    attempt: contract.attempt,
  );
  final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
  final calls = tools.registry.prepare([
    LlmToolCall(
      id: 'contract',
      name: contract.toolName,
      arguments: jsonEncode(arguments),
    ),
  ], budget);
  final result = await tools.registry.execute(
    calls,
    budget,
    extraResultTokens: 0,
  );
  if (result.outcomes.single.result.errorCode != null) return '';
  try {
    final reply = tools.finish('回答正文');
    return contract.signature(reply);
  } on FormatException {
    return '';
  }
}

BuddyTurnTools _tools(
  BuddyMode mode, {
  List<Memory> memories = const [
    Memory(id: 'memory-1', content: '喜欢先看例子', isPinned: true),
  ],
  String userMessage = '',
  MemorySearch? memorySearch,
  QuestionAttemptsLookup? questionAttemptsLookup,
  Question? question,
  Attempt? attempt,
}) => BuddyTurnTools(
  BuddyContext(
    now: DateTime(2026, 11, 6),
    mode: mode,
    memories: memories,
    question: question ?? const Question(id: 'q-1', stem: '求极限'),
    attempt:
        attempt ??
        const Attempt(id: 'attempt-1', questionId: 'q-1', answerText: 'x = 1'),
    memorySearch: memorySearch ?? (query, limit) async => const [],
    questionAttemptsLookup:
        questionAttemptsLookup ??
        (questionId, {int limit = 5}) async => const [
          Attempt(
            id: 'attempt-1',
            questionId: 'q-1',
            answerText: 'x = 1',
            isCorrect: true,
          ),
        ],
  ),
  userMessage: userMessage,
);

Map<String, Object?> _withoutItemField(
  Map<String, Object?> arguments,
  String listField,
  String itemField,
) {
  final items = (arguments[listField]! as List)
      .whereType<Map>()
      .map((item) => Map<String, Object?>.from(item))
      .toList(growable: false);
  return {
    ...arguments,
    listField: [
      for (final item in items) {...item}..remove(itemField),
    ],
  };
}

void main() {
  const memory = Memory(id: 'memory-1', content: '喜欢先看例子', isPinned: true);
  final contracts = <_Contract>[
    _Contract(
      mode: BuddyMode.chat,
      toolName: searchMemoriesTool,
      memories: const [memory],
      arguments: {'query': '例子'},
      signature: (_) => '已查',
    ),
    _Contract(
      mode: BuddyMode.chat,
      toolName: updateMemoryTool,
      memories: const [memory],
      arguments: {'op': 'add', 'content': '喜欢先看例子', 'is_pinned': true},
      userMessage: '记住：喜欢先看例子',
      signature: (reply) => [
        for (final draft in reply.memories)
          '${draft.action.value}|${draft.content}|${draft.isPinned}|'
              '${draft.source.value}',
      ].join(';'),
    ),
    _Contract(
      mode: BuddyMode.chat,
      toolName: proposeQuestionsTool,
      arguments: {
        'items': [
          {
            'stem': '求极限 lim(x->0) sin(x)/x',
            'reference_solution': '用等价无穷小得到 1',
            'suggested_tags': ['极限'],
          },
        ],
      },
      signature: (reply) => [
        for (final draft in reply.questionProposals)
          '${draft.stem}|${draft.suggestedTags.join(",")}',
      ].join(';'),
    ),
    _Contract(
      mode: BuddyMode.grade,
      toolName: gradeAttemptTool,
      question: const Question(id: 'q-1', stem: '求极限'),
      attempt: const Attempt(
        id: 'attempt-1',
        questionId: 'q-1',
        answerText: '1',
      ),
      arguments: {
        'model_result': 'correct',
        'model_basis': '依据洛必达法则核对无误',
        'error_line': null,
        'suggested_mastery': 'mastered',
      },
      signature: (reply) {
        final grade = reply.gradeResult;
        if (grade == null) return '';
        return '${grade.modelResult.value}|${grade.modelBasis}|'
            '${grade.suggestedMastery?.value}';
      },
    ),
    _Contract(
      mode: BuddyMode.chat,
      toolName: getAttemptsTool,
      arguments: {'question_id': 'q-1', 'limit': 3},
      signature: (_) => '已读',
    ),
    _Contract(
      mode: BuddyMode.chat,
      toolName: proposeCitationsTool,
      arguments: {
        'citations': [
          {'material_id': 'mat-1', 'page_no': 3, 'quote': '原文逐字摘录'},
        ],
      },
      signature: (reply) => [
        for (final draft in reply.citations)
          '${draft.materialId}|${draft.pageNo}|${draft.quote}',
      ].join(';'),
    ),
  ];

  test('每种模式暴露的写工具都有扁平 JSON Schema 契约样例', () async {
    final exposed = {
      for (final mode in BuddyMode.values)
        for (final tool in _tools(mode).registry.schemas) tool.name,
    };
    expect(contracts.map((c) => c.toolName).toSet(), exposed);
    for (final mode in BuddyMode.values) {
      for (final tool in _tools(mode).registry.schemas) {
        final props = tool.parameters['properties'] as Map?;
        expect(props, isNotNull);
        expect(
          props!.containsKey('input'),
          isFalse,
          reason: '${tool.name} 不再使用旧的 input/zod 嵌套包装',
        );
      }
    }
  });

  test('工具说明来自提示词资源', () {
    const promptKeys = {
      searchMemoriesTool: 'tool.search_memories',
      updateMemoryTool: 'tool.update_memory',
      proposeQuestionsTool: 'tool.propose_questions',
      gradeAttemptTool: 'tool.grade_attempt',
      getAttemptsTool: 'tool.get_attempts',
      proposeCitationsTool: 'tool.propose_citations',
      readMaterialPageTool: 'tool.read_material_page',
      searchSourcesTool: 'tool.search_sources',
    };
    for (final mode in BuddyMode.values) {
      for (final tool in _tools(mode).registry.schemas) {
        final key = promptKeys[tool.name];
        expect(key, isNotNull, reason: '${tool.name} 没有登记提示词段落');
        expect(
          tool.description,
          PromptText.instance[key!],
          reason: '${tool.name} 的说明应当来自 app/assets/prompts/',
        );
      }
    }
  });

  test('工具执行前校验扁平 schema 的必填字段', () async {
    for (final contract in contracts) {
      final tool = _tools(
        contract.mode,
        question: contract.question,
        attempt: contract.attempt,
      ).registry.schemas.singleWhere((t) => t.name == contract.toolName);
      final properties = (tool.parameters['properties']! as Map)
          .cast<String, Object?>();
      final required = (tool.parameters['required'] as List? ?? const [])
          .cast<String>();
      final baseline = await _signature(contract, contract.arguments);
      expect(baseline, isNotEmpty, reason: '${contract.toolName} 的样例应当能解析出内容');

      for (final field in required) {
        expect(
          contract.arguments,
          contains(field),
          reason: '${contract.toolName} 的样例缺少 schema 必填字段 $field',
        );
        final withoutField = Map<String, Object?>.from(contract.arguments)
          ..remove(field);
        expect(
          await _signature(contract, withoutField),
          isEmpty,
          reason: '${contract.toolName}.$field 在 schema 里必填，解析器没有读它',
        );

        final property = properties[field];
        if (property is! Map) continue;
        final items = property['items'];
        if (items is! Map) continue;
        final itemRequired = items['required'];
        if (itemRequired is! List) continue;
        for (final itemField in itemRequired.cast<String>()) {
          for (final item in contract.arguments[field]! as List) {
            expect(item, contains(itemField));
          }
          expect(
            await _signature(
              contract,
              _withoutItemField(contract.arguments, field, itemField),
            ),
            isEmpty,
            reason: '${contract.toolName}.$field.$itemField 在 schema 里必填',
          );
        }
      }
    }
  });

  test('每个模式声明的工具与能力矩阵一致', () {
    for (final mode in BuddyMode.values) {
      final capabilities = BuddyCapabilities.of(mode);
      final declared = {
        for (final tool in _tools(mode).registry.schemas) tool.name,
      };
      expect(declared.contains(searchMemoriesTool), capabilities.memories);
      expect(declared.contains(updateMemoryTool), capabilities.memories);
      expect(declared.contains(proposeCitationsTool), capabilities.citations);
      expect(
        declared.contains(proposeQuestionsTool),
        capabilities.proposeQuestion,
      );
      expect(declared.contains(gradeAttemptTool), capabilities.gradeAttempt);
      expect(declared.contains(getAttemptsTool), capabilities.getAttempts);
    }
  });

  test('批改工具不暴露 attempt_id 与 feedback，model_basis 可选且限 120 字', () async {
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
    final tools = _tools(BuddyMode.grade);
    final schema = tools.registry.schemas.singleWhere(
      (tool) => tool.name == gradeAttemptTool,
    );
    final props = schema.parameters['properties']! as Map;
    expect(props.containsKey('attempt_id'), isFalse);
    expect(props.containsKey('feedback'), isFalse);
    expect(props.containsKey('error_line'), isTrue);
    expect(schema.parameters['required'], ['model_result']);

    final accepted = await tools.registry.execute(
      tools.registry.prepare([
        LlmToolCall(
          id: 'contract-error-line',
          name: gradeAttemptTool,
          arguments: jsonEncode({'model_result': 'wrong', 'error_line': 2}),
        ),
      ], budget),
      budget,
      extraResultTokens: 0,
    );
    expect(accepted.outcomes.single.result.errorCode, isNull);
    final grade = tools.finish('回答正文').gradeResult;
    expect(grade?.attemptId, 'attempt-1');
    expect(grade?.errorLine, 2);
    expect(grade?.modelBasis, isEmpty);
    expect(grade?.suggestedMastery, isNull);

    final tooLong = await tools.registry.execute(
      tools.registry.prepare([
        LlmToolCall(
          id: 'contract-long-basis',
          name: gradeAttemptTool,
          arguments: jsonEncode({
            'model_result': 'wrong',
            'model_basis': '据' * (gradeBasisMaxChars + 1),
          }),
        ),
      ], budget),
      budget,
      extraResultTokens: 0,
    );
    expect(tooLong.outcomes.single.result.errorCode, 'invalid_args');
  });

  test('掌握度建议只接受四档或留空，不允许把未评价当成一个评分', () async {
    final tools = _tools(BuddyMode.grade);
    final schema = tools.registry.schemas.singleWhere(
      (tool) => tool.name == gradeAttemptTool,
    );
    final mastery =
        (schema.parameters['properties'] as Map)['suggested_mastery'] as Map;
    expect(mastery['enum'], ['unmastered', 'vague', 'basic', 'mastered', null]);
    for (final invalid in ['unrated', '']) {
      final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
      final batch = await tools.registry.execute(
        tools.registry.prepare([
          LlmToolCall(
            id: 'grade-$invalid',
            name: gradeAttemptTool,
            arguments: jsonEncode({
              'model_result': 'correct',
              'suggested_mastery': invalid,
            }),
          ),
        ], budget),
        budget,
        extraResultTokens: 0,
      );
      expect(batch.outcomes.single.result.errorCode, 'invalid_args');
    }
    expect(tools.finish('没有给出有效建议。').gradeResult, isNull);
  });

  test('update_memory 不暴露 source 参数且 get_attempts 可省略当前题编号', () async {
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
    final tools = _tools(
      BuddyMode.chat,
      questionAttemptsLookup: (questionId, {int limit = 5}) async => [
        Attempt(
          id: 'previous',
          questionId: 'q-1',
          submittedAt: DateTime.utc(2026, 11, 1),
          approach: '两边同除以 2',
          imageHashes: ['old-photo'],
        ),
      ],
    );
    final memorySchema = tools.registry.schemas.singleWhere(
      (tool) => tool.name == updateMemoryTool,
    );
    expect(
      (memorySchema.parameters['properties']! as Map).containsKey('source'),
      isFalse,
    );

    final attemptsResult = await tools.registry.execute(
      tools.registry.prepare([
        LlmToolCall(
          id: 'contract-default-q',
          name: getAttemptsTool,
          arguments: jsonEncode({'limit': 1}),
        ),
      ], budget),
      budget,
      extraResultTokens: 0,
    );
    expect(attemptsResult.outcomes.single.result.errorCode, isNull);
    final result = attemptsResult.outcomes.single.result.content as Map;
    expect(result['question_id'], 'q-1');
    final previous = (result['attempts'] as List).single as Map;
    expect(previous['answer'], '两边同除以 2');
    expect(previous['image_count'], 1);
    expect(jsonEncode(previous), isNot(contains('old-photo')));
  });
}

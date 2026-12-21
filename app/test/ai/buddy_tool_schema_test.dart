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
      toolName: manageMemoryTool,
      memories: const [memory],
      arguments: {
        'action': 'add',
        'content': '喜欢先看例子',
        'is_pinned': true,
        'source': 'user',
      },
      userMessage: '记住：喜欢先看例子',
      signature: (reply) => [
        for (final draft in reply.memories)
          '${draft.action.value}|${draft.content}|${draft.isPinned}|'
              '${draft.source.value}',
      ].join(';'),
    ),
    _Contract(
      mode: BuddyMode.chat,
      toolName: proposeQuestionTool,
      arguments: {
        'stem': '求极限 lim(x->0) sin(x)/x',
        'reference_solution': '用等价无穷小得到 1',
        'suggested_tags': ['极限'],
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
        'attempt_id': 'attempt-1',
        'model_result': 'correct',
        'model_basis': '依据洛必达法则核对无误',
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
      manageMemoryTool: 'tool.manage_memory',
      proposeQuestionTool: 'tool.propose_question',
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
      expect(declared.contains(manageMemoryTool), capabilities.memories);
      expect(declared.contains(proposeCitationsTool), capabilities.citations);
      expect(
        declared.contains(proposeQuestionTool),
        capabilities.proposeQuestion,
      );
      expect(declared.contains(gradeAttemptTool), capabilities.gradeAttempt);
      expect(declared.contains(getAttemptsTool), capabilities.getAttempts);
    }
  });

  test('批改编号与当前作答不一致时按参数错误拒绝', () async {
    final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
    Map<String, Object?> arguments(String attemptId) => {
      'attempt_id': attemptId,
      'model_result': 'wrong',
      'model_basis': '移项之后符号应当相反',
    };

    final mismatched = _tools(BuddyMode.grade);
    final rejected = await mismatched.registry.execute(
      mismatched.registry.prepare([
        LlmToolCall(
          id: 'contract-mismatch',
          name: gradeAttemptTool,
          arguments: jsonEncode(arguments('attempt-2')),
        ),
      ], budget),
      budget,
      extraResultTokens: 0,
    );
    expect(rejected.outcomes.single.result.errorCode, 'invalid_args');
    expect(mismatched.finish('回答正文').gradeResult, isNull);

    final matched = _tools(BuddyMode.grade);
    final accepted = await matched.registry.execute(
      matched.registry.prepare([
        LlmToolCall(
          id: 'contract-match',
          name: gradeAttemptTool,
          arguments: jsonEncode(arguments('attempt-1')),
        ),
      ], budget),
      budget,
      extraResultTokens: 0,
    );
    expect(accepted.outcomes.single.result.errorCode, isNull);
    expect(matched.finish('回答正文').gradeResult?.attemptId, 'attempt-1');
  });
}

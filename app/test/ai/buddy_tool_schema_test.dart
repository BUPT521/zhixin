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

/// 把一份参数包成接口里看到的形状：只有一段 `input_text`，参数的 JSON 文本
/// 在 `text` 里。
Map<String, Object?> _wire(Map<String, Object?> arguments) => {
  'input': [
    {
      'type': 'input_text',
      'text': jsonEncode(arguments),
      'zod': _zodOf(arguments),
    },
  ],
};

/// 参数里列出的各项类型，去掉零散字段之后剩下的形状。
Map<String, Object?> _zodOf(Map<String, Object?> arguments) => {
  'properties': arguments,
};

/// 一个工具的契约样例：一份合法规格，以及从解析结果里取出可比较的签名。
class _Contract {
  const _Contract({
    required this.mode,
    required this.toolName,
    required this.arguments,
    required this.signature,
    this.memories = const [],
    this.userMessage = '',
  });

  final BuddyMode mode;
  final String toolName;

  /// 解析器读到的参数；发请求时由 [_wire] 包成接口里的形状。
  final Map<String, Object?> arguments;
  final String Function(BuddyReply reply) signature;

  /// 上下文里已有的记忆：修改与删除只接受本轮看过的编号。
  final List<Memory> memories;

  /// 本轮用户原话：声称“用户明说”时用它核对。
  final String userMessage;
}

/// 解析一次工具调用；系统学习缺步骤时按格式错误处理，签名留空。
Future<String> _signature(
  _Contract contract,
  Map<String, Object?> arguments,
) async {
  final tools = _tools(
    contract.mode,
    memories: contract.memories,
    userMessage: contract.userMessage,
  );
  final budget = LlmRequestBudget(timeout: const Duration(seconds: 1));
  final calls = tools.registry.prepare([
    LlmToolCall(
      id: 'contract',
      name: contract.toolName,
      arguments: jsonEncode(_wire(arguments)),
    ),
  ], budget);
  final result = await tools.registry.execute(
    calls,
    budget,
    extraResultTokens: 0,
  );
  if (result.outcomes.single.result.errorCode != null) return '';
  try {
    final reply = tools.finish(contract.mode == BuddyMode.plan ? '' : '回答正文');
    return contract.signature(reply);
  } on FormatException {
    return '';
  }
}

BuddyTurnTools _tools(
  BuddyMode mode, {
  List<Memory> memories = const [
    Memory(id: 'memory-1', kind: MemoryKind.semantic, content: '喜欢先看例子'),
  ],
  String userMessage = '',
  MemorySearch? memorySearch,
}) => BuddyTurnTools(
  BuddyContext(
    now: DateTime(2026, 11, 6),
    mode: mode,
    memories: memories,
    memorySearch: memorySearch ?? (query, limit) async => const [],
  ),
  userMessage: userMessage,
);

/// 工具声明的参数形状（zod.properties.properties）。
Map<String, Object?> _declaredObjectProperties(LlmTool tool) {
  final input = (tool.parameters['properties']! as Map)['input'] as Map;
  final item = ((input['items'] as Map)['properties']! as Map)['zod'] as Map;
  final declared = (item['properties']! as Map)['properties'] as Map;
  return (declared['properties'] as Map? ?? const {}).cast<String, Object?>();
}

/// 去掉数组里每一条的某个字段，其余参数保持不变。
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
  const memory = Memory(
    id: 'memory-1',
    kind: MemoryKind.semantic,
    content: '喜欢先看例子',
  );
  final contracts = <_Contract>[
    _Contract(
      mode: BuddyMode.chat,
      toolName: addMemoryTool,
      arguments: {
        'kind': 'semantic',
        'content': '喜欢先看例子',
        'source': 'user',
        'quote': '喜欢先看例子',
      },
      userMessage: '记住：喜欢先看例子',
      signature: (reply) => [
        for (final draft in reply.memories)
          '${draft.action.value}|${draft.kind.value}|${draft.content}|'
              '${draft.source.value}',
      ].join(';'),
    ),
    _Contract(
      mode: BuddyMode.chat,
      toolName: updateMemoryTool,
      memories: const [memory],
      arguments: {'memory_id': 'm1', 'content': '喜欢先看例题', 'source': 'inferred'},
      signature: (reply) => [
        for (final draft in reply.memories)
          '${draft.action.value}|${draft.targetId}|${draft.content}',
      ].join(';'),
    ),
    _Contract(
      mode: BuddyMode.chat,
      toolName: deleteMemoryTool,
      memories: const [memory],
      arguments: {'memory_id': 'm1', 'source': 'inferred'},
      signature: (reply) => [
        for (final draft in reply.memories)
          '${draft.action.value}|${draft.targetId}|${draft.content}',
      ].join(';'),
    ),
    _Contract(
      mode: BuddyMode.chat,
      toolName: searchMemoryTool,
      memories: const [memory],
      arguments: {'memory_id': 'm1'},
      signature: (_) => '已读',
    ),
    _Contract(
      mode: BuddyMode.chat,
      toolName: proposeNextStepsTool,
      arguments: {
        'steps': [
          {
            'title': '重做第 8 题',
            'action': '不看答案',
            'end_condition': '写出放缩依据',
            'minutes': 20,
          },
        ],
      },
      signature: (reply) => [
        for (final draft in reply.nextSteps)
          '${draft.title}|${draft.action}|${draft.endCondition}|${draft.minutes}',
      ].join(';'),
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
    _Contract(
      mode: BuddyMode.check,
      toolName: proposeAssessmentTool,
      arguments: {'result': '独立完成', 'basis': '依据原文'},
      signature: (reply) {
        final assessment = reply.assessment;
        if (assessment == null) return '';
        return '${assessment.result}|${assessment.basis}';
      },
    ),
    _Contract(
      mode: BuddyMode.plan,
      toolName: proposeStudyStepsTool,
      arguments: {
        'steps': [
          {
            'title': '读第 1–2 页',
            'page_from': 1,
            'page_to': 2,
            'note': '先看定义',
            'is_prerequisite': false,
          },
        ],
      },
      signature: (reply) => [
        for (final draft in reply.studySteps)
          '${draft.title}|${draft.pageFrom}|${draft.pageTo}|${draft.note}|'
              '${draft.isPrerequisite}',
      ].join(';'),
    ),
  ];

  test('每种模式暴露的工具都有契约样例', () async {
    final exposed = {
      for (final mode in BuddyMode.values)
        for (final tool in _tools(mode).registry.schemas) tool.name,
    };
    expect(contracts.map((contract) => contract.toolName).toSet(), exposed);
  });

  test('每一项类别枚举都是三类标签', () {
    for (final mode in BuddyMode.values) {
      for (final tool in _tools(mode).registry.schemas) {
        final kind = _declaredObjectProperties(tool)['kind'];
        if (kind is! Map) continue;
        expect(kind['enum'], [
          'episodic',
          'semantic',
          'procedural',
        ], reason: '${tool.name} 的 kind 只有三类（ADR-0051）');
      }
    }
  });

  test('工具说明来自提示词资源', () {
    const promptKeys = {
      addMemoryTool: 'tool.add_memory',
      updateMemoryTool: 'tool.update_memory',
      deleteMemoryTool: 'tool.delete_memory',
      searchMemoryTool: 'tool.search_memory',
      proposeNextStepsTool: 'tool.propose_next_steps',
      proposeCitationsTool: 'tool.propose_citations',
      proposeAssessmentTool: 'tool.propose_assessment',
      proposeStudyStepsTool: 'tool.propose_study_steps',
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

  test('工具执行前校验 schema 的必填字段', () async {
    for (final contract in contracts) {
      final tool = _tools(contract.mode).registry.schemas
          .singleWhere((tool) => tool.name == contract.toolName);
      // 参数的形状记在 zod.properties 里，必填字段从这一份读出。
      final zod = ((tool.parameters['properties']! as Map)['input'] as Map);
      final item = ((zod['items'] as Map)['properties']! as Map)['zod'] as Map;
      final declared = (item['properties']! as Map)['properties'] as Map;
      final properties = (declared['properties']! as Map)
          .cast<String, Object?>();
      final required = (declared['required']! as List).cast<String>();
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
            expect(
              item,
              contains(itemField),
              reason:
                  '${contract.toolName} 的 $field 条目样例缺少 schema 必填字段 '
                  '$itemField',
            );
          }
          expect(
            await _signature(
              contract,
              _withoutItemField(contract.arguments, field, itemField),
            ),
            isEmpty,
            reason:
                '${contract.toolName} 的 $field 条目里 $itemField 在 schema 里必填，'
                '解析器没有读它',
          );
        }
      }
    }
  });

  test('每个模式声明的提案工具与能力矩阵一致', () {
    for (final mode in BuddyMode.values) {
      final capabilities = BuddyCapabilities.of(mode);
      final declared = {
        for (final tool in _tools(mode).registry.schemas) tool.name,
      };
      expect(
        declared.contains(addMemoryTool) &&
            declared.contains(updateMemoryTool) &&
            declared.contains(deleteMemoryTool) &&
            declared.contains(searchMemoryTool),
        capabilities.memories,
        reason: '${mode.value} 的记忆工具与能力矩阵不一致',
      );
      expect(
        declared.contains(proposeNextStepsTool),
        capabilities.nextSteps,
        reason: '${mode.value} 的下一步建议与能力矩阵不一致',
      );
      expect(
        declared.contains(proposeCitationsTool),
        capabilities.citations,
        reason: '${mode.value} 的引用提案与能力矩阵不一致',
      );
      expect(
        declared.contains(proposeAssessmentTool),
        capabilities.assessment,
        reason: '${mode.value} 的学习判断与能力矩阵不一致',
      );
      expect(
        declared.contains(proposeStudyStepsTool),
        capabilities.studySteps,
        reason: '${mode.value} 的学习步骤与能力矩阵不一致',
      );
    }
  });
}

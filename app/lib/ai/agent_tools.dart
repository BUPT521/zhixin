import 'dart:async';
import 'dart:convert';

import 'llm_client.dart';
import 'llm_context_budget.dart';

/// 一次工具调用的参数，直接是扁平业务 JSON Schema 对应的对象。
typedef ToolArguments = Map<String, Object?>;

/// 工具的参数声明与实现共用一份定义，只有声明会发送给模型。
///
/// 工具按运行时职责分为只读查询 [QueryTool] 与结构化暂存 [EmitTool] 两类
/// （ADR-0166），取代此前 `continuesAfterText` 与动态 `continuesTurn` 的混用。
sealed class AgentTool {
  const AgentTool({
    required this.schema,
    required this.execute,
    this.partialList,
    this.validateItem,
  });

  final LlmTool schema;
  final FutureOr<AgentToolResult> Function(
    ToolArguments arguments,
    int resultTokens,
  )
  execute;

  /// 为真时即使本步模型已经输出正文，也把工具结果交回模型继续下一轮推理。
  bool get continuesAfterText;

  /// 可选提案允许保留同一批中合格的条目。完整方案使用默认的整批校验。
  final String? partialList;

  /// 在筛除无效项之前校验本轮上下文，确保报错指向原数组下标。
  final String? Function(ToolArguments item)? validateItem;

  Future<AgentToolResult> _invoke(
    ToolArguments arguments,
    int resultTokens,
    AnswerProgress? progress,
  ) async {
    final problem = _validateArguments(
      schema.parameters,
      arguments,
      '',
      partialList: partialList,
    );
    if (problem != null) return AgentToolResult.invalid(problem);
    if (partialList case final field?) {
      final items = arguments[field] as List;
      final properties = schema.parameters['properties'] as Map;
      final itemSchema = (properties[field] as Map)['items'] as Map;
      final valid = <Object?>[];
      final problems = <String>[];
      for (var index = 0; index < items.length; index++) {
        final item = items[index];
        final path = '$field[$index]';
        final itemProblem = _validateArguments(itemSchema, item, path);
        if (itemProblem != null) {
          problems.add(itemProblem);
          continue;
        }
        final issue = item is ToolArguments ? validateItem?.call(item) : null;
        if (issue != null) {
          problems.add('$path.$issue');
          continue;
        }
        valid.add(item);
      }
      final detail = validateItem == null ? problems.take(1) : problems;
      if (valid.isEmpty) {
        return AgentToolResult.invalid(
          problems.isEmpty ? '$field 不能为空' : detail.join('，'),
        );
      }
      arguments = {...arguments, field: valid};
      if (continuesAfterText) progress?.report(AnswerPhase.reading);
      final result = await execute(arguments, resultTokens);
      if (problems.isNotEmpty && result.errorCode == null) {
        return result.withNote(
          '已忽略 ${problems.length} 条无效项：${detail.join('，')}',
        );
      }
      return result;
    }
    if (continuesAfterText) progress?.report(AnswerPhase.reading);
    return await execute(arguments, resultTokens);
  }
}

/// 纯只读查询工具：结果必须回传模型继续推理；同批不同 [serialGroup] 的查询
/// 可并行执行，返回时按原调用顺序回填并统一扣减上下文空间。
final class QueryTool extends AgentTool {
  const QueryTool({
    required super.schema,
    required super.execute,
    this.serialGroup,
    super.partialList,
  });

  /// 共享同一份读取预算或编号序列的串行分组；为空时可与同批任何查询并行。
  final Object? serialGroup;

  @override
  bool get continuesAfterText => true;
}

/// 结构化产出工具：只暂存本轮草案，不要求回传结果；同一步已有正文时可直接收束。
final class EmitTool extends AgentTool {
  const EmitTool({
    required super.schema,
    required super.execute,
    super.partialList,
    super.validateItem,
  });

  @override
  bool get continuesAfterText => false;
}

class AgentToolResult {
  const AgentToolResult(this.content, {this.continuesTurn = false})
    : errorCode = null,
      madeProgress = true;

  const AgentToolResult.unchanged(this.content, {this.continuesTurn = false})
    : errorCode = null,
      madeProgress = false;

  const AgentToolResult.error(String code, this.content)
    : errorCode = code,
      madeProgress = false,
      continuesTurn = false;

  const AgentToolResult.invalid(String message)
    : this.error('invalid_args', message);

  final Object content;
  final String? errorCode;
  final bool madeProgress;

  /// 工具执行结果要求继续回传模型推理（例如检索或重复候选确认）。
  final bool continuesTurn;

  /// 在成功结果的文本说明末尾附加提示，保持原有的进度与续接标记。
  AgentToolResult withNote(String note) {
    final text = note.trim();
    if (text.isEmpty || errorCode != null) return this;
    final body = content;
    if (body is! String) return this;
    final nextContent = '$body（$text）';
    return madeProgress
        ? AgentToolResult(nextContent, continuesTurn: continuesTurn)
        : AgentToolResult.unchanged(nextContent, continuesTurn: continuesTurn);
  }

  String get encoded => jsonEncode({
    if (errorCode case final code?) ...{
      'code': code,
      'error': content,
    } else
      'result': content,
  });

  LlmMessage messageFor(String callId) =>
      LlmMessage.toolResult(callId: callId, content: encoded);
}

typedef PreparedToolCall = ({
  LlmToolCall call,
  AgentTool? tool,
  ToolArguments? arguments,
  bool conflict,
  String signature,
});

typedef AgentToolOutcome = ({AgentToolResult result, LlmMessage message});

class AgentToolBatch {
  const AgentToolBatch(this.outcomes);

  final List<AgentToolOutcome> outcomes;

  bool get madeProgress => outcomes.any((entry) => entry.result.madeProgress);
  bool get continuesTurn => outcomes.any((entry) => entry.result.continuesTurn);

  /// 批次内出现可由模型修正或重试的工具错误（排除未开放工具）时为真。
  bool get hasRecoverableError => outcomes.any(
    (entry) =>
        entry.result.errorCode != null &&
        entry.result.errorCode != 'tool_unavailable',
  );
}

/// 一轮回答可用的工具。声明与执行使用同一份注册表，批次按模型顺序完成。
class AgentToolSet {
  AgentToolSet(Iterable<AgentTool> tools) : _tools = _index(tools);

  final Map<String, AgentTool> _tools;
  final _usedIds = <String>{};
  var _generatedId = 0;
  static const _reservedPayloadTokens = 96;

  List<LlmTool> get schemas => [for (final tool in _tools.values) tool.schema];

  void reserveHistory(Iterable<LlmMessage> messages) {
    for (final message in messages) {
      _usedIds.addAll(message.toolCalls.map((call) => call.id));
      if (message.toolCallId case final id?) _usedIds.add(id);
    }
  }

  List<PreparedToolCall> prepare(
    List<LlmToolCall> calls,
    LlmRequestBudget budget,
  ) {
    final seenIds = <String>{};
    final seenCalls = <(String, String, String)>{};
    final availableIds = {
      for (final call in calls)
        if (_callId.hasMatch(call.id) && _usedIds.add(call.id)) call.id,
    };
    final prepared = <PreparedToolCall>[];
    for (final call in calls) {
      budget.check();
      if (!seenCalls.add((call.id, call.name, call.arguments))) continue;
      final conflict = call.id.isNotEmpty && !seenIds.add(call.id);
      final arguments = call.argumentsObject;
      prepared.add((
        call: LlmToolCall(
          id: availableIds.remove(call.id) ? call.id : _nextId(),
          name: _toolName.hasMatch(call.name) ? call.name : 'invalid_tool',
          arguments: arguments == null ? '{}' : call.arguments,
        ),
        tool: _tools[call.name],
        arguments: arguments,
        conflict: conflict,
        signature: _callSignature(call.name, arguments, call.arguments),
      ));
    }
    return prepared;
  }

  /// 续接前为每个结果保留消息包装和简短回执的空间。
  int reservedResultTokens(
    List<PreparedToolCall> calls,
    LlmContextBudget contextBudget,
  ) {
    var reserved = 0;
    for (final entry in calls) {
      reserved +=
          _reservedPayloadTokens +
          contextBudget.messageTokens(
            LlmMessage.toolResult(callId: entry.call.id, content: ''),
          );
    }
    return reserved;
  }

  Future<AgentToolBatch> execute(
    List<PreparedToolCall> calls,
    LlmRequestBudget budget, {
    required int extraResultTokens,
  }) async {
    final results = List<AgentToolResult?>.filled(calls.length, null);
    final lanes = <List<int>>[];
    final grouped = <Object, List<int>>{};
    final sequential = <int>[];
    for (var i = 0; i < calls.length; i++) {
      final entry = calls[i];
      final tool = entry.tool;
      if (tool is QueryTool && !entry.conflict && entry.arguments != null) {
        final group = tool.serialGroup;
        if (group == null) {
          lanes.add([i]);
        } else {
          grouped
              .putIfAbsent(group, () {
                final lane = <int>[];
                lanes.add(lane);
                return lane;
              })
              .add(i);
        }
      } else {
        sequential.add(i);
      }
    }
    if (sequential.isNotEmpty) lanes.add(sequential);

    Future<void> runLane(List<int> indices, int initialExtra) async {
      var laneExtra = initialExtra;
      for (final i in indices) {
        budget.check();
        final entry = calls[i];
        final result = await _execute(
          entry,
          _reservedPayloadTokens + laneExtra,
          budget.cancelToken?.progress,
        );
        results[i] = result;
        final encoded = result.messageFor(entry.call.id).content;
        laneExtra += _reservedPayloadTokens - estimateLlmTextTokens(encoded);
      }
    }

    budget.check();
    if (lanes.isEmpty) return const AgentToolBatch([]);
    if (lanes.length == 1) {
      await runLane(lanes.single, extraResultTokens);
    } else {
      final perLane = extraResultTokens > 0
          ? extraResultTokens ~/ lanes.length
          : extraResultTokens;
      await Future.wait([for (final lane in lanes) runLane(lane, perLane)]);
    }
    budget.check();
    final outcomes = <AgentToolOutcome>[
      for (var i = 0; i < calls.length; i++)
        (
          result: results[i]!,
          message: results[i]!.messageFor(calls[i].call.id),
        ),
    ];
    return AgentToolBatch(outcomes);
  }

  Future<AgentToolResult> _execute(
    PreparedToolCall call,
    int resultTokens,
    AnswerProgress? progress,
  ) async {
    if (call.conflict) {
      return const AgentToolResult.error(
        'duplicate_call_id',
        '同一步的调用编号冲突，请重新调用',
      );
    }
    final tool = call.tool;
    if (tool == null) {
      return const AgentToolResult.error('tool_unavailable', '本轮未开放此工具');
    }
    final arguments = call.arguments;
    if (arguments == null) {
      return const AgentToolResult.invalid('工具参数必须是 JSON 对象');
    }
    try {
      return await tool._invoke(arguments, resultTokens, progress);
    } on Exception {
      return const AgentToolResult.error('execution_failed', '工具执行失败，请调整参数后重试');
    }
  }

  static String _callSignature(
    String name,
    ToolArguments? arguments,
    String rawArguments,
  ) {
    final body = arguments == null ? rawArguments : _canonicalJson(arguments);
    return '$name\u0000$body';
  }

  static String _canonicalJson(Object? value) {
    if (value is Map) {
      final entries = [
        for (final entry in value.entries)
          MapEntry('${entry.key}', _canonicalJson(entry.value)),
      ]..sort((left, right) => left.key.compareTo(right.key));
      final body = entries
          .map((entry) => '${jsonEncode(entry.key)}:${entry.value}')
          .join(',');
      return '{$body}';
    }
    if (value is List) return '[${value.map(_canonicalJson).join(',')}]';
    return jsonEncode(value);
  }

  String _nextId() {
    String id;
    do {
      id = 'call_zhixin_${++_generatedId}';
    } while (!_usedIds.add(id));
    return id;
  }

  static final _toolName = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');
  static final _callId = RegExp(r'^[a-zA-Z0-9_-]+$');

  static Map<String, AgentTool> _index(Iterable<AgentTool> tools) {
    final indexed = <String, AgentTool>{};
    for (final tool in tools) {
      final name = tool.schema.name;
      if (!_toolName.hasMatch(name) || indexed.containsKey(name)) {
        throw ArgumentError.value(name, 'tool.name', '工具名称无效或重复');
      }
      indexed[name] = tool;
    }
    return indexed;
  }
}

/// 校验本地工具所用的 JSON Schema 关键字，错误指明参数路径。
String? _validateArguments(
  Map schema,
  Object? value,
  String path, {
  String? partialList,
}) {
  final type = schema['type'];
  final types = type is List ? type : [type];
  final label = path.isEmpty ? '参数' : path;
  if (!types.any(
    (type) => switch (type) {
      'object' => value is Map<String, Object?>,
      'array' => value is List,
      'string' => value is String,
      'integer' => value is int,
      'number' => value is num,
      'boolean' => value is bool,
      'null' => value == null,
      _ => throw StateError('不支持的工具参数类型：$type'),
    },
  )) {
    return '$label 类型错误，应为 ${types.join(' 或 ')}';
  }
  if (schema['enum'] case final List values when !values.contains(value)) {
    return '$label 应为 ${values.join('、')} 之一';
  }
  if (value is Map<String, Object?>) {
    final properties = schema['properties'] as Map;
    final required = schema['required'] as List? ?? const [];
    if (schema['additionalProperties'] == false) {
      for (final key in value.keys) {
        if (!properties.containsKey(key)) {
          final field = path.isEmpty ? key : '$path.$key';
          return '不支持参数 $field';
        }
      }
    }
    for (final entry in properties.entries) {
      final key = entry.key as String;
      final field = path.isEmpty ? key : '$path.$key';
      if (!value.containsKey(key)) {
        if (required.contains(key)) return '缺少 $field';
        continue;
      }
      final fieldSchema = entry.value as Map;
      final problem = _validateArguments(
        key == partialList ? ({...fieldSchema}..remove('items')) : fieldSchema,
        value[key],
        field,
      );
      if (problem != null) return problem;
    }
  }
  if (value is List) {
    if (schema['minItems'] case final int min when value.length < min) {
      return '$label 至少需要 $min 项';
    }
    if (schema['maxItems'] case final int max when value.length > max) {
      return '$label 最多允许 $max 项';
    }
    if (schema['items'] case final Map items) {
      for (var index = 0; index < value.length; index++) {
        final problem = _validateArguments(
          items,
          value[index],
          '$path[$index]',
        );
        if (problem != null) return problem;
      }
    }
  }
  if (schema['minimum'] case final int min when value is int && value < min) {
    return '$label 必须大于或等于 $min';
  }
  if (schema['maximum'] case final int max when value is int && value > max) {
    return '$label 不能超过 $max';
  }
  if (value is String) {
    if (schema['minLength'] case final int min
        when value.trim().runes.length < min) {
      return '$label 不能为空';
    }
    if (schema['maxLength'] case final int max
        when value.trim().runes.length > max) {
      return '$label 最多允许 $max 个字符';
    }
  }
  return null;
}

/// 本轮材料读取与补搜共用的字数预算；默认五万字以内，先读先占。
class AgentReadBudget {
  AgentReadBudget([this.remaining = 48000]);

  int remaining;

  bool get exhausted => remaining <= 0;

  /// 取 [chars] 个字符的预算；不够时返回空并保持剩余量不变。
  bool take(int chars) {
    if (chars <= 0) return true;
    if (chars > remaining) return false;
    remaining -= chars;
    return true;
  }
}

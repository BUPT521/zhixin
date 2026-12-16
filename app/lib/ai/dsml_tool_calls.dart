import 'dart:convert';

import 'llm_failure.dart';

/// 正文里带出来的 DSML 工具调用。
///
/// DeepSeek V4 系列用 DSML 标记发起工具调用，正常情况下服务端会把它解析成
/// `function_call` 条目；上游偶发把整段标记写进正文时，客户端在这里把它读回
/// 结构化调用，并从正文里删掉标记。也接受整段响应里没有标记的普通正文。
class DsmlRead {
  const DsmlRead({required this.text, required this.calls});

  /// 删掉标记之后的正文；没有正文时为空串。
  final String text;

  /// 从标记里读出的工具调用；读不出来时为空。
  final List<LlmToolCall> calls;
}

/// DSML 标记里包住标记名的两段竖线与名字；拼开写，避免源码里出现完整标记。
const String _tagOpen =
    '<'
    '｜'
    'DSML'
    '｜';
const String _tagClose =
    '</'
    '｜'
    'DSML'
    '｜';
const String _markerBare =
    '｜'
    'DSML'
    '｜';

/// 从正文里读出 DSML 工具调用，并删掉标记。
///
/// 解析分两步：先按 `invoke` 标签读出工具名与参数，再把正文里的 DSML 块全部
/// 删掉。块可能不止一段（上游偶发把两次调用各包一段），每一段都按“开标签到
/// 最近的块闭合标记”删除，没有闭合标记的那一段删到正文末尾，前面的正文保留；
/// 闭合标记之后的正文照常保留。参数读不出来时只删标记，不生成工具调用，正文里
/// 因此不会留下原始标记（[02 第 8 章 V1、V6]）。
DsmlRead readDsmlToolCalls(String text) {
  if (!text.contains(_markerBare)) {
    return DsmlRead(text: text, calls: const []);
  }
  return DsmlRead(text: _withoutTags(text), calls: _callsIn(text));
}

/// 增量可能在标记中间结束。未确定的后缀留在原始缓冲区，
/// 下一段到达后仍可识别普通正文中的小于号。
String dsmlPreview(String text) {
  final start = text.lastIndexOf('<');
  if (start >= 0 && text.length - start < _tagClose.length) {
    final suffix = text.substring(start);
    if (_tagOpen.startsWith(suffix) || _tagClose.startsWith(suffix)) {
      text = text.substring(0, start);
    }
  }
  return text.contains(_markerBare) ? _withoutTags(text) : text;
}

String _withoutTags(String text) {
  var cleaned = text;
  while (true) {
    final start = cleaned.indexOf(_tagOpen);
    if (start < 0) break;
    final block = cleaned.substring(start);
    final close =
        (_invokeOpen.matchAsPrefix(block) == null
                ? _wrapperClose
                : _invokeClose)
            .firstMatch(block);
    if (close == null) {
      // 没有闭合标记：这一块延伸到正文末尾，后面的内容都算标记内容。
      cleaned = cleaned.substring(0, start);
      break;
    }
    cleaned =
        '${cleaned.substring(0, start)}'
        '${cleaned.substring(start + close.end)}';
  }
  // 没有块结构的孤立标记与残留标签一并删掉。
  cleaned = cleaned.replaceAll(_anyTag, '').replaceAll(_markerBare, '');
  return cleaned.trim();
}

final RegExp _wrapperClose = RegExp(
  '$_tagClose\\s*(?:tool_calls|function_calls|calls)\\s*>',
);

final RegExp _invokeClose = RegExp('$_tagClose\\s*invoke\\s*>');
final RegExp _invokeOpen = RegExp('$_tagOpen\\s*invoke\\s+([^>]*)>');

final RegExp _parameterOpen = RegExp(
  '$_tagOpen\\s*parameter\\s+name="([^"]+)"(?:\\s+string="(true|false)")?\\s*>',
);

/// 任意 DSML 开标签或闭标签；删参数值里残留的结构时使用。
final RegExp _anyTag = RegExp(
  '<'
  r'\/?'
  '｜'
  'DSML'
  '｜'
  r'\s*[a-z_]*(?:\s+[^>]*)?>',
);

final RegExp _attribute = RegExp(r'([a-z_]+)="([^"]*)"');

List<LlmToolCall> _callsIn(String block) {
  final openings = _invokeOpen.allMatches(block).toList(growable: false);
  final calls = <LlmToolCall>[];
  // 同一段正文里重复出现的相同调用只算一次：两段包里写了同一个调用时，
  // 编号不同会让下游按“不同调用”执行两次。
  final seen = <(String, String)>{};
  for (var index = 0; index < openings.length; index++) {
    final opening = openings[index];
    final name = _readAttribute(opening.group(1) ?? '', 'name');
    if (name == null || name.isEmpty) continue;
    final bodyEnd = index + 1 < openings.length
        ? openings[index + 1].start
        : block.length;
    final body = block.substring(opening.end, bodyEnd);
    final close = _invokeClose.firstMatch(body);
    final arguments = _argumentsIn(
      close == null ? body : body.substring(0, close.start),
    );
    if (arguments == null) continue;
    final encoded = jsonEncode(arguments);
    if (!seen.add((name, encoded))) continue;
    calls.add(
      LlmToolCall(
        id: 'dsml-${calls.length + 1}',
        name: name,
        arguments: encoded,
      ),
    );
  }
  return calls;
}

/// 读出 `invoke` 里的参数，拼成工具参数对象。
///
/// 参数名与工具的参数名一致时按名字取值；参数名是 `input` 时，值可能是
/// 一段 `input_text` 列表，里面再套一层 JSON，这一层也在这里拆开。参数为空
/// 或拆不出对象时返回空，调用方按解析失败处理。
Map<String, Object?>? _argumentsIn(String body) {
  final openings = _parameterOpen.allMatches(body).toList(growable: false);
  if (openings.isEmpty) return null;
  final arguments = <String, Object?>{};
  for (var index = 0; index < openings.length; index++) {
    final opening = openings[index];
    final name = opening.group(1) ?? '';
    final stringValue = opening.group(2) != 'false';
    final valueEnd = index + 1 < openings.length
        ? openings[index + 1].start
        : body.length;
    final value = _cleanValue(body.substring(opening.end, valueEnd));
    if (name.isEmpty || value.isEmpty) continue;
    if (name == 'input') {
      final unwrapped = _unwrapInput(value);
      if (unwrapped != null) arguments.addAll(unwrapped);
      continue;
    }
    arguments[name] = stringValue ? value : _jsonOrString(value);
  }
  return arguments.isEmpty ? null : arguments;
}

/// 参数值去掉两侧空白与可能残留的闭合标记。
String _cleanValue(String value) {
  var text = value.trim();
  final closing = RegExp('$_tagClose\\s*parameter\\s*>');
  final match = closing.firstMatch(text);
  if (match != null) text = text.substring(0, match.start);
  // 值后面可能跟着工具调用与标记自己的闭合标签，一并删掉，避免结构进入参数。
  return text.replaceAll(_anyTag, '').trim();
}

/// `input` 参数的三种形态：JSON 对象、`input_text` 列表、套在列表里的坏 JSON。
Map<String, Object?>? _unwrapInput(String value) {
  final decoded = _tryJson(value);
  if (decoded is Map<String, Object?>) return decoded;
  var inner = value;
  if (decoded is List) {
    final texts = <String>[];
    for (final entry in decoded) {
      if (entry is Map && entry['text'] is String) {
        texts.add(entry['text'] as String);
      }
    }
    if (texts.isNotEmpty) inner = texts.join('\n');
  }
  final nested = _tryJson(inner);
  if (nested is Map<String, Object?>) return nested;
  return _lenientObject(inner.isEmpty ? value : inner);
}

/// 从坏掉的 JSON 里按字段名取字符串；只用于上游没有正确转义引号的情况。
Map<String, Object?>? _lenientObject(String value) {
  final fields = <String, Object?>{};
  for (final key in const ['result', 'basis']) {
    final match = RegExp('"$key"\\s*:\\s*"((?:[^"\\\\]|\\\\.)*)"')
        .firstMatch(value);
    if (match == null) continue;
    fields[key] = _unescape(match.group(1) ?? '');
  }
  return fields.isEmpty ? null : fields;
}

String _unescape(String value) =>
    value.replaceAll(r'\"', '"').replaceAll(r'\\', r'\');

Object? _jsonOrString(String value) {
  final decoded = _tryJson(value);
  return decoded ?? value;
}

Object? _tryJson(String value) {
  final text = value.trim();
  if (text.isEmpty) return null;
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

String? _readAttribute(String source, String name) {
  for (final match in _attribute.allMatches(source)) {
    if (match.group(1) == name) return match.group(2);
  }
  return null;
}

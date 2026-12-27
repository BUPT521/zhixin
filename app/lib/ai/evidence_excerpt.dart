import '../domain/models/evidence.dart';

/// 给本轮已经选中的题目或作答片段注明出处。首轮摘要折叠了空白，补搜则
/// 保留原文，并给出从零开始的码位偏移。两者都只截取 [excerpt] 内的文字。
String evidenceExcerpt(EvidenceHit hit, String excerpt, {int? runeOffset}) {
  if (hit.questionFields.isEmpty || excerpt.isEmpty) return excerpt;
  if (runeOffset == null &&
      hit.snippetField != null &&
      excerpt == hit.snippet) {
    return '【${_speakerLabel(hit.snippetField!)}】$excerpt';
  }
  final unknown = '【归属未核实】$excerpt';
  String normalize(String value) =>
      runeOffset == null ? value.replaceAll(RegExp(r'\s+'), ' ').trim() : value;
  final source = normalize(hit.text);
  final summary = runeOffset == null && source != excerpt;
  final prefix = summary && excerpt.startsWith('…') ? '…' : '';
  final suffix = summary && excerpt.endsWith('…') ? '…' : '';
  if (excerpt.length <= prefix.length + suffix.length) return unknown;
  final body = excerpt.substring(prefix.length, excerpt.length - suffix.length);
  final int start;
  if (runeOffset != null) {
    // 对齐 String.substring 的 UTF-16 下标，返回给模型的偏移仍按码位计数。
    start = source.runes
        .take(runeOffset)
        .fold<int>(0, (n, point) => n + (point > 0xffff ? 2 : 1));
  } else if (prefix.isEmpty && source.startsWith(body) && suffix.isNotEmpty) {
    start = 0;
  } else if (suffix.isEmpty && source.endsWith(body) && prefix.isNotEmpty) {
    start = source.length - body.length;
  } else {
    start = _snippetStart(hit, source, body);
  }
  if (start < 0 || !source.startsWith(body, start)) return unknown;
  final end = start + body.length;
  final parts = <String>[];
  var cursor = 0;
  for (final entry in hit.questionFields.entries) {
    final field = entry.key;
    final value = normalize(entry.value);
    if (value.isEmpty) continue;
    // 旧思路若已并入作答，展示字段会合并重复内容，检索正文则仍保留两份。
    // 用末段的实际位置核对反馈和参考解法，不能认领前面恰好相同的文字。
    final at = switch (field) {
      QuestionField.answer => 0,
      QuestionField.approach => cursor == 0 ? 0 : cursor + 1,
      QuestionField.feedback ||
      QuestionField.referenceSolution => source.length - value.length,
      _ => source.indexOf(value, cursor),
    };
    if (at < cursor ||
        at + value.length > source.length ||
        !source.startsWith(value, at)) {
      return unknown;
    }
    cursor = at + value.length;
    if (at >= end || cursor <= start) continue;
    final piece = body.substring(
      (at - start).clamp(0, body.length),
      (cursor - start).clamp(0, body.length),
    );
    if (piece.trim().isEmpty) continue;
    parts.add('【${_speakerLabel(field)}】$piece');
  }
  return parts.isEmpty ? unknown : '$prefix${parts.join('\n')}$suffix';
}

/// 同一句话可能同时出现在作答和搭子反馈中。只有字面命中的原文位置
/// 恰好落在唯一一处摘录内，才据此区分这些片段的出处。
int _snippetStart(EvidenceHit hit, String source, String body) {
  final first = source.indexOf(body);
  if (first < 0 || source.indexOf(body, first + 1) < 0) return first;
  final offset = hit.location.offset;
  if (!hit.literal ||
      offset == null ||
      offset <= 0 ||
      offset > hit.text.length) {
    return -1;
  }
  final anchor = hit.text
      .substring(0, offset - 1)
      .replaceAll(RegExp(r'\s+'), ' ')
      .trimLeft()
      .length;
  final from = (anchor - body.length + 1).clamp(0, source.length);
  final start = source.indexOf(body, from);
  if (start < 0 || start > anchor) return -1;
  final next = source.indexOf(body, start + 1);
  return next >= 0 && next <= anchor ? -1 : start;
}

String _speakerLabel(QuestionField field) => switch (field) {
  QuestionField.answer => '用户作答',
  QuestionField.approach => '用户思路',
  _ => field.label,
};

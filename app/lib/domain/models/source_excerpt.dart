import '../rules/content_identity.dart';
import 'chat_message.dart';
import 'evidence.dart';

/// 键为来源标识。直接指定整条记录时没有摘录，查找页选中的片段保留原文位置。
typedef SelectedSources = Map<String, SourceExcerpt?>;

/// 用户在发送前核对的摘录或已附材料。移除只取消本轮选择，不改原记录。
typedef SourcePreview = ({
  String id,
  String label,
  String? excerpt,
  bool document,
});

/// 查找页只交接版本和位置，不另存一份旧原文。发送时在同一来源的当前正文
/// 中取回用户看到的那一段。位置按查找摘要折叠空白后的文本计算。
class SourceExcerpt {
  const SourceExcerpt._(this._version, this._start, this._end, this.field);

  final String _version;
  final int _start;
  final int _end;
  final QuestionField? field;

  static String _normalize(String value) =>
      value.replaceAll(RegExp(r'\s+'), ' ').trim();

  // 同一段话从作答挪到反馈时，拼接后的索引正文和提交时间都可能相同。
  static String _versionOf(EvidenceHit hit, QuestionField? field) {
    final location = hit.location;
    return contentHash(
      [
        hit.identity,
        hit.sourceVersion,
        hit.messageRole?.name,
        location.conversationId,
        location.materialId,
        location.pageNo,
        location.questionId,
        location.attemptId,
        if (field != null) hit.questionFields[field],
      ].join('\n').codeUnits,
    );
  }

  static SourceExcerpt? capture(
    EvidenceHit hit, {
    QuestionField? field,
    String? excerpt,
  }) {
    if (hit.sourceVersion == null) return null;
    final text = field == null ? hit.text : hit.questionFields[field];
    if (text == null) return null;
    final source = _normalize(text);
    final shown = _normalize(excerpt ?? hit.snippet);
    if (shown.isEmpty && source.isNotEmpty) return null;
    var body = shown;
    var start = source.indexOf(body);
    if (start < 0) {
      // 首尾省略号仅用于显示。原文自带的省略号优先按原字匹配。
      body = shown
          .replaceFirst(RegExp(r'^…'), '')
          .replaceFirst(RegExp(r'…$'), '');
      if (body.isEmpty) return null;
      start =
          shown.startsWith('…') && !shown.endsWith('…') && source.endsWith(body)
          ? source.length - body.length
          : source.indexOf(body);
    }
    if (start < 0) return null;
    return SourceExcerpt._(
      _versionOf(hit, field),
      start,
      start + body.length,
      field,
    );
  }

  bool matches(EvidenceHit current) =>
      current.sourceVersion != null && _versionOf(current, field) == _version;

  EvidenceHit? resolve(EvidenceHit current) {
    if (!matches(current)) return null;
    final text = field == null ? current.text : current.questionFields[field];
    if (text == null) return null;
    final source = _normalize(text);
    if (_end > source.length) return null;
    final snippet = [
      if (_start > 0) '…',
      source.substring(_start, _end),
      if (_end < source.length) '…',
    ].join();
    // 无题名时标题可能是整段题干。只用说话人、页码和栏目说明摘录来源。
    final title = switch (current.kind) {
      EvidenceKind.message when current.messageRole == MessageRole.user =>
        '用户原话',
      EvidenceKind.message when current.messageRole == MessageRole.assistant =>
        '搭子的回答',
      EvidenceKind.materialPage when current.location.pageNo != null =>
        '第 ${current.location.pageNo} 页摘录',
      _ => '用户选中的摘录',
    };
    return current.copyWith(
      title: title,
      snippet: snippet,
      snippetField: field,
    );
  }
}

import 'search_terms.dart';

/// 一次查询的形态：按原样匹配，还是按关键词切分。
///
/// 题号、公式、带下划线的符号和被引号括起来的原句按原样查找，不对整句切词，
/// 否则 `例 3-2`、`f(x)`、`a_b` 会被拆成单字，命中大量近似记录；普通问句继续
/// 使用关键词检索，整句原样匹配同时保留，命中原文时以字面命中优先。
class QueryShape {
  const QueryShape({
    required this.text,
    required this.literal,
    this.quoted = false,
  });

  final String text;

  /// 是否只按原样查找，不再拆成关键词。
  final bool literal;

  /// 是否由引号明确指定整句原样匹配；为真时即使没有字面命中也不回退到索引。
  final bool quoted;

  /// 关键词检索使用的词；字面查询为空。
  List<String> get terms => literal ? const [] : searchTerms(text);

  /// 只用于查找页的全文检索。比较对象明确时，去掉提问的句式，
  /// 避免仅仅出现“有什么区别”的讨论挤到两项内容都出现的原文之前。
  /// 引号和公式始终沿用原文，业务库的精确查找仍使用 [text]。
  String get libraryKeywords {
    if (literal) return text;
    final cleaned = text
        .replaceFirst(_comparisonStart, '')
        .replaceFirst(_comparisonEnd, '')
        .trim();
    if (cleaned == text || cleaned.isEmpty) return text;
    final phrase = cleaned
        .replaceFirst(_politeLead, '')
        .replaceFirst(_endingPunctuation, '')
        .trim();
    // 用户已用空格或标点分开对象时，只去掉独立的连接词，保留词内的“与”和“和”。
    final parts = phrase
        .split(_comparisonSeparator)
        .where((part) => part.isNotEmpty && !_joiners.contains(part))
        .toList();
    if (parts.length >= 2) return parts.join(' ');

    // “熵与秩”只有一个切点。多个切点时，若只有一种分法不拆出单字，
    // 如“参与和旁观”“共和制与君主制”，采用这一种。仍有歧义就保留原问句。
    final links = _comparisonLink
        .allMatches(phrase)
        .where((m) => m.start > 0 && m.end < phrase.length)
        .toList();
    final candidates = links.length <= 1
        ? links
        : links
              .where((m) => m.start >= 2 && phrase.length - m.end >= 2)
              .toList();
    if (candidates.length != 1) return text;
    final link = candidates.single;
    return phrase.replaceRange(link.start, link.end, ' ');
  }

  bool get isEmpty => text.trim().isEmpty;
}

final _politeLead = RegExp(r'^请问[，,\s]*');
final _comparisonStart = RegExp(
  r'^(?:请问[，,\s]*)?(?:如何|怎么|怎样)(?:区分|区别|比较|辨别)\s*',
);
final _comparisonEnd = RegExp(
  r'(?:到底|究竟)?(?:有什么|有何|有哪些|的)(?:区别|不同|差别|差异|异同|关系|联系|共同点)(?:呢|吗)?[？?。！!]*$',
);
final _endingPunctuation = RegExp(r'[？?。！!]+$');
final _comparisonSeparator = RegExp(r'[、，,\s]+');
const _joiners = {'以及', '和', '与', '跟'};
final _comparisonLink = RegExp(_joiners.join('|'));

final RegExp _literalMarks = RegExp(r'''[()\[\]{}_^=<>%*+/\\|"'“”‘’「」『』]''');

final RegExp _referenceLook = RegExp(
  r'^(?:例|第|题)?\s*[\p{L}]*\d[\d\-–—.．、]*$',
  unicode: true,
);

final RegExp _quotePairs = RegExp(r'''^(["“”'‘’])(.*)(["“”'‘’])$''');

QueryShape shapeQuery(String raw) {
  var text = raw.trim();
  var literal = false;
  var isQuoted = false;
  final quoted = _quotePairs.firstMatch(text);
  if (quoted != null) {
    text = quoted.group(2)!.trim();
    literal = true;
    isQuoted = true;
  }
  if (!literal) {
    literal = _literalMarks.hasMatch(text) || _referenceLook.hasMatch(text);
  }
  return QueryShape(text: text, literal: literal, quoted: isQuoted);
}

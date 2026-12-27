/// 本地检索的统一规则：查询切词、二元组与摘要片段。
///
/// [searchTerms] 去掉虚词得到查询词，[bigrams] 是标题、摘要与记忆正文排序共用
/// 的一套二元组规则，[searchSnippet] 是唯一的摘要入口。关键词索引由 zvec 的
/// 全文子查询承担（ADR-0024），这里不再提供 SQL 侧的切词表达式。
library;

import 'text.dart';

/// 本地检索的关键词切分：去掉标点，保留单字术语；[maxTerms] 为空时不限制个数。
///
/// 只用于把当前问题与材料页、较早记录做粗匹配，不替代语义检索。
/// 用户整句提问时，再按常见虚词切开；否则整句连在一起，永远匹配不上
/// 材料页里的短句。单字标签术语（例如“熵”“秩”）也要能检索，因此不再按
/// 长度过滤，只去掉空白与标点。
/// 不收“中、上、下、对”等单字，避免把“上下界定理”“对称矩阵”“积分中值定理”
/// 等常见数学术语拆碎。
const _stopWords = [
  '的',
  '是',
  '在',
  '有',
  '和',
  '与',
  '我',
  '你',
  '他',
  '她',
  '它',
  '这',
  '那',
  '什么',
  '怎么',
  '怎样',
  '如何',
  '为什么',
  '请问',
  '请',
  '帮',
  '一下',
  '告诉',
  '吗',
  '呢',
  '吧',
  '啊',
  '里',
  '个',
  '还',
  '就',
  '也',
  '都',
  '很',
  '能',
  '会',
  '要',
  '把',
  '被',
  '给',
  '从',
  '到',
  '为',
  '以',
  '及',
  '或',
  '而',
  '但',
  '如果',
  '因为',
  '所以',
  '可以',
  '需要',
  '应该',
];

List<String> searchTerms(String query, {int? maxTerms}) {
  final parts = query
      .split(RegExp(r'[\s，。；：！？、,.;:?!()（）《》【】"“”‘’\-—…]+'))
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList(growable: false);
  final terms = <String>[];
  for (final part in parts) {
    if (part.length <= 4) {
      terms.add(part);
      continue;
    }
    final pieces = part
        .split(RegExp(_stopWords.join('|')))
        .map((piece) => piece.trim())
        .where((piece) => piece.isNotEmpty);
    if (pieces.isEmpty) {
      terms.add(part);
    } else {
      terms.addAll(pieces);
    }
  }
  final unique = <String>[];
  for (final term in terms) {
    if (!unique.contains(term)) unique.add(term);
  }
  if (unique.isEmpty) {
    final single = query.trim();
    return single.isEmpty ? const [] : [single];
  }
  return maxTerms == null
      ? unique
      : unique.take(maxTerms).toList(growable: false);
}

/// 全文检索（zvec 的 FTS 一路）用的查询串：按 [searchTerms] 拆出实词，用空格
/// 连起来。
///
/// 引擎按词元匹配，整句自然语言提问里的虚词、标点与疑问句式在索引里没有对应的
/// 词元，直接传整句会让这一路一条也命不中；先切词再拼，检索只看实词，先后仍由
/// 引擎的相关度给出。查询本身没有可用实词时退回原文，交给引擎按自己的分词处理。
String ftsQuery(String query) {
  final terms = searchTerms(query, maxTerms: 16);
  return terms.isEmpty ? query.trim() : terms.join(' ');
}

/// 范围内的每个词都须出现在同一摘录，公式和题号仍核对词尾边界。
bool containsSearchTerms(String excerpt, List<String> terms) =>
    terms.isNotEmpty &&
    terms.every((term) => literalMatchIndex(excerpt, term) >= 0);

/// 在同一段原文里找出能放下所有实词的第一个窗口。一个词离最右侧的
/// 命中太远时，只向前移动这个词的起点，不枚举长页上的全部位置组合。
({int start, int end})? _sharedWindow(
  String text,
  Iterable<String> terms,
  int limit,
) {
  final words = terms.map((term) => term.trim().toLowerCase()).toList();
  if (words.length < 2 || words.any((w) => w.isEmpty || w.length > limit)) {
    return null;
  }
  final lower = text.toLowerCase();
  if (lower.length != text.length) return null;
  final offsets = List.filled(words.length, -1);
  var from = 0;
  while (from < lower.length) {
    var start = lower.length;
    var end = 0;
    for (final (i, word) in words.indexed) {
      if (offsets[i] < from) {
        offsets[i] = _literalFrom(lower, word, from);
        if (offsets[i] < 0) return null;
      }
      if (offsets[i] < start) start = offsets[i];
      final after = offsets[i] + word.length;
      if (after > end) end = after;
    }
    if (end - start <= limit) return (start: start, end: end);
    from = end - limit;
  }
  return null;
}

/// 字面查找的摘要遵循与筛选相同的词尾边界，关键词检索仍按词项定位。
String searchSnippet(
  String content,
  Iterable<String> terms, {
  int limit = 80,
  int Function()? fallbackAt,
  bool literal = false,
  bool preferShared = false,
}) {
  final text = content.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.length <= limit) return text;
  bool cutsPair(int offset) =>
      offset < text.length && (text.codeUnitAt(offset) & 0xfc00) == 0xdc00;
  String around(int at, {int through = 0}) {
    // 长原话优先保留命中部分，再向前取上下文。UTF-16 下标落在代理对
    // 中间时向内收一位，摘录才仍能在原文中逐字核对。
    final minimum = (through - limit).clamp(0, at);
    var start = (at - limit ~/ 3).clamp(minimum, text.length);
    var end = (start + limit).clamp(start, text.length);
    if (start < end && cutsPair(start)) start++;
    if (start < end && cutsPair(end)) end--;
    return '${start > 0 ? '…' : ''}${text.substring(start, end)}'
        '${end < text.length ? '…' : ''}';
  }

  if (preferShared && !literal) {
    final window = _sharedWindow(text, terms, limit);
    if (window != null) {
      return around(window.start, through: window.end);
    }
  }
  var matchAt = -1;
  var matchEnd = 0;
  late final lower = text.toLowerCase();
  for (final term in terms) {
    final index = literal
        ? literalMatchIndex(text, term)
        : lower.indexOf(term.toLowerCase());
    if (index >= 0 && (matchAt < 0 || index < matchAt)) {
      matchAt = index;
      matchEnd = index + term.length;
      if (matchAt == 0) break;
    }
  }
  if (matchAt < 0) {
    // 没有字面命中时按调用方给的原文位置取窗口：语义一路命中的是长页里的某
    // 一段，从页首截一百个字看不出命中的是哪一段。位置按原文长度给出，压缩
    // 空白之后按比例折算到这段文本里。
    final hint = fallbackAt?.call();
    if (hint == null || hint <= 0 || content.isEmpty) {
      return truncateCodePoints(text, limit);
    }
    final ratio = (hint / content.length).clamp(0.0, 1.0);
    return around((ratio * text.length).round());
  }
  return around(matchAt, through: matchEnd);
}

/// 字面命中：查询原文出现在 [text] 中，且命中之后不紧接数字、字母或下划线，
/// 没有命中时返回 -1，命中时返回第一个满足边界的位置。
///
/// 边界规则与检索 SQL 里的字面命中表达式一致，“例 3-2”因此不会命中
/// “例 3-20”，“a_b”不会命中“a_bc”。第一次出现的位置紧接这些字符时继续往
/// 后找，因此“例 3-20，见例 3-2”仍能命中“例 3-2”。材料列表与材料选择器用
/// 它决定一条命中是否成立、写哪一种原因，记录检索在 SQL 里用同一条规则。
int literalMatchIndex(String text, String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return -1;
  return _literalFrom(text.toLowerCase(), needle, 0);
}

int _literalFrom(String haystack, String needle, int from) {
  while (from <= haystack.length - needle.length) {
    final index = haystack.indexOf(needle, from);
    if (index < 0) return -1;
    final after = index + needle.length;
    if (hasLiteralBoundary(haystack, after)) {
      return index;
    }
    from = index + 1;
  }
  return -1;
}

/// 材料阅读页按原文定位。摘要折叠了空白，比较两项时要恢复中间的换行，
/// 也不能跳到页首只出现其中一项的位置。
String? materialSearchPhrase(
  String content,
  String snippet,
  List<String> terms,
) {
  final shown = snippet.replaceAll(RegExp(r'^…|…$'), '').trim();
  if (shown.isEmpty) return null;
  final shared = _sharedWindow(shown, terms, shown.length);
  final phrase = shared == null
      ? shown
      : shown.substring(shared.start, shared.end);
  final pattern = phrase.split(RegExp(r'\s+')).map(RegExp.escape).join(r'\s+');
  for (final match in RegExp(pattern).allMatches(content)) {
    if (hasLiteralBoundary(content, match.end)) return match.group(0);
  }
  return null;
}

/// 一段正文里与查询逐字相同的全部位置，按先后排列，用于在材料内定位与高亮。
///
/// 材料内查找可以翻到所有包含查询的地方。从全库查找进入时，[requireBoundary]
/// 让高亮与 [literalMatchIndex] 一致，避免把“例 3-20”也标为“例 3-2”。
List<int> literalOccurrences(
  String text,
  String query, {
  bool requireBoundary = false,
}) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return const [];
  final haystack = text.toLowerCase();
  final positions = <int>[];
  var from = 0;
  while (from <= haystack.length - needle.length) {
    final index = haystack.indexOf(needle, from);
    if (index < 0) break;
    if (requireBoundary &&
        !hasLiteralBoundary(haystack, index + needle.length)) {
      from = index + 1;
      continue;
    }
    positions.add(index);
    from = index + needle.length;
  }
  return positions;
}

/// 数字、ASCII 字母与下划线紧跟在查询词后面时，仍是同一个题号或符号。
bool hasLiteralBoundary(String text, int end) =>
    end >= text.length || !_isWordCodeUnit(text.codeUnitAt(end));

bool _isWordCodeUnit(int code) =>
    (code >= 0x30 && code <= 0x39) ||
    (code >= 0x41 && code <= 0x5a) ||
    (code >= 0x61 && code <= 0x7a) ||
    code == 0x5f;

bool _isWord(int rune) =>
    bigramRanges.any((range) => rune >= range.$1 && rune <= range.$2);

List<String> bigrams(String text) {
  final tokens = <String>[];
  final segment = <int>[];
  void flush() {
    for (var i = 0; i + 1 < segment.length; i++) {
      tokens.add(String.fromCharCodes(segment.getRange(i, i + 2)));
    }
    if (segment.isNotEmpty) tokens.add(String.fromCharCodes(segment));
    segment.clear();
  }

  for (final rune in text.split('\u0000').first.runes.take(maxInputLength)) {
    if (bigramSpaces.contains(rune)) {
      flush();
    } else if (_isWord(rune)) {
      // 字母统一转成小写，查询与正文因此按同一套词比对。
      segment.add(rune >= 0x41 && rune <= 0x5a ? rune + 0x20 : rune);
    }
  }
  flush();
  return tokens;
}

/// 判断字母数字用的码位区间。
///
/// 覆盖 ASCII、拉丁扩展、希腊、西里尔、希伯来、阿拉伯、天城文等南亚文字、
/// 韩文谚文、平假名与片假名、中日韩汉字与扩展区，以及全角数字与字母。区间
/// 之外的字符按标点处理，中文、英文、数字与常用符号的切分因此一致。
const List<(int, int)> bigramRanges = [
  (0x0030, 0x0039),
  (0x0041, 0x005a),
  (0x005f, 0x005f),
  (0x0061, 0x007a),
  (0x00c0, 0x024f),
  (0x0250, 0x02af),
  (0x0370, 0x03ff),
  (0x0400, 0x052f),
  (0x0591, 0x05ff),
  (0x0600, 0x06ff),
  (0x0900, 0x1fff),
  (0x2e80, 0x2fff),
  (0x3040, 0x30ff),
  (0x3400, 0x4dbf),
  (0x4e00, 0x9fff),
  (0xa000, 0xa48f),
  (0xac00, 0xd7af),
  (0xf900, 0xfaff),
  (0xff10, 0xff19),
  (0xff21, 0xff3a),
  (0xff41, 0xff5a),
  (0xff66, 0xff9f),
  (0x20000, 0x2fa1f),
];

/// 判断空白用的码位。
const List<int> bigramSpaces = [
  0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0x85, 0xa0, 0x1680, //
  0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, //
  0x2008, 0x2009, 0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000,
];

/// 一次切词最多读入的字符数。
const int maxInputLength = 20000;

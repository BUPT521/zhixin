import 'package:flutter/rendering.dart' show RenderObject, RenderParagraph;
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/rules/markdown_fence.dart';
import '../../domain/rules/search_terms.dart';
import '../design/theme.dart';
import '../shared/markdown_extensions.dart';

/// 避开 `gpt_markdown`（E010–E013）与流式公式替身（E020–E021）占用的私用区码位。
const String _currentFindOpen = '\uE030';
const String _currentFindClose = '\uE031';
const String _otherFindOpen = '\uE032';
const String _otherFindClose = '\uE033';
const String _citationOpen = '\uE034';
const String _citationClose = '\uE035';

final RegExp _sentinelPattern = RegExp(r'[\uE030-\uE035]');

/// 与 [zhixinInlinePatterns] 的 `==...==`、`^...^`、`~...~` 保持同口径的正则。
final RegExp _markHighlightRegex = RegExp(
  r'(?<!=)==(?!\s)(?:[^=\n]|=(?!=))+?(?<!\s)==(?!=)',
);
final RegExp _superscriptRegex = RegExp(
  r'(?<!\[|\^)\^(?!\s)[^\^\s\[\]\n]{1,24}\^(?!\^)',
);
final RegExp _subscriptRegex = RegExp(r'(?<!~)~(?!\s)[^~\s\n]{1,24}~(?!~)');
final RegExp _highlightInnerHint = RegExp(r'[*_`$^~\[<\\\uE030-\uE035]');

final RegExp _htmlCommentRegex = RegExp(r'<!--[\s\S]*?(?:-->|$)');
final RegExp _htmlCdataRegex = RegExp(r'<!\[CDATA\[[\s\S]*?(?:\]\]>|$)');
final RegExp _htmlTagRegex = RegExp(
  r'<(?:!DOCTYPE\b|\?[\s\S]*?\?>|/?[a-zA-Z][a-zA-Z0-9:-]*(?:[^>"'
  "'"
  r']|"[^"]*"|'
  "'"
  r"[^']*')*/?>|(?:https?|mailto):[^<>\s]+|[^\s<>@]+@[^\s<>@]+\.[^\s<>@]+)",
  caseSensitive: false,
);
final RegExp _htmlOpenTagNameRegex = RegExp(
  r'<([a-zA-Z][a-zA-Z0-9:-]*)\b(?:[^>"'
  "'"
  r']|"[^"]*"|'
  "'"
  r"[^']*')*>",
);
final RegExp _htmlEntityRegex = RegExp(
  r'&(?:#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]+);',
);
final RegExp _footnoteRefRegex = RegExp(r'\[\^[^\s\]]+\]');
final RegExp _sourceTagRefRegex = RegExp(r'\[\d+\]');
final RegExp _pipeDelimiterRowRegex = RegExp(
  r'^\s*(?:\|(?:\s*:?-+:?\s*\|)+\s*|(?:\s*:?-+:?\s*\|)+\s*:?-+:?\s*\|?)$',
);
final RegExp _atxHeadingPrefixRegex = RegExp(r'^ {0,3}#{1,6}(?:[ \t]+|$)');
final RegExp _atxHeadingSuffixRegex = RegExp(r'[ \t]+#+[ \t]*$');
final RegExp _setextUnderlineRegex = RegExp(r'^ {0,3}(?:=+|-+)[ \t]*$');
final RegExp _blockquotePrefixRegex = RegExp(r'^ {0,3}(?:>[ \t]?)+');
final RegExp _unorderedListPrefixRegex = RegExp(
  r'^\s*[-*+][ \t]+(?:\[[ xX]\][ \t]+)?',
);
final RegExp _orderedListPrefixRegex = RegExp(
  r'^\s*\d{1,9}[.)][ \t]+(?:\[[ xX]\][ \t]+)?',
);
final RegExp _bareTaskPrefixRegex = RegExp(r'^\s*\[[ xX]\][ \t]+');
final RegExp _horizontalRuleRegex = RegExp(
  r'^ {0,3}(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})$',
);
final RegExp _containerCloseRegex = RegExp(r'^ {0,3}:{3,}[ \t]*$');
final RegExp _containerOpenPrefixRegex = RegExp(
  r'^ {0,3}:{3,}[ \t]*[a-zA-Z][a-zA-Z0-9_-]*[ \t]*',
);
final RegExp _footnoteDefPrefixRegex = RegExp(r'^ {0,3}\[\^[^\]]+\]:[ \t]*');
final RegExp _linkDefLineRegex = RegExp(r'^ {0,3}\[(?!\^)[^\]]+\]:[ \t]*\S.*$');
final RegExp _whitespaceCharRegex = RegExp(r'\s');

const Set<String> _opaqueHtmlElements = <String>{
  'script',
  'style',
  'svg',
  'pre',
  'code',
  'kbd',
};

final List<InlinePattern>
_sentinelPatterns = List<InlinePattern>.unmodifiable(<InlinePattern>[
  InlinePattern(
    pattern: RegExp(
      '$_currentFindOpen([^$_currentFindOpen$_currentFindClose\\n]+)$_currentFindClose',
    ),
    builder: _buildCurrentFindSpan,
  ),
  InlinePattern(
    pattern: RegExp(
      '$_otherFindOpen([^$_otherFindOpen$_otherFindClose\\n]+)$_otherFindClose',
    ),
    builder: _buildOtherFindSpan,
  ),
  InlinePattern(
    pattern: RegExp(
      '$_citationOpen([^$_citationOpen$_citationClose\\n]+)$_citationClose',
    ),
    builder: _buildCitationSpan,
  ),
]);

final List<InlinePattern> _materialHighlightInnerPatterns =
    List<InlinePattern>.unmodifiable(<InlinePattern>[
      zhixinInlinePatterns[1],
      zhixinInlinePatterns[2],
      ..._sentinelPatterns,
    ]);

/// 材料阅读页共用的行内扩展规则：保留 `==高亮==`、`^上标^`、`~下标~`，并解析
/// [annotateMaterialMarkdown] 写入的查找与引用标记。
///
/// `==...==` 使用材料版构建器，使被高亮标记包裹的查找词与引文仍能展开标记而不会
/// 露出控制字符；`zhixinInlinePatterns` 本身与对话页缓存不受影响。保持顶层唯一
/// 引用以维持 `GptMarkdownConfig.isSame` 缓存命中。
final List<InlinePattern> zhixinMaterialHighlightPatterns =
    List<InlinePattern>.unmodifiable(<InlinePattern>[
      InlinePattern(
        pattern: _markHighlightRegex,
        builder: _buildMaterialHighlightSpan,
      ),
      zhixinInlinePatterns[1],
      zhixinInlinePatterns[2],
      ..._sentinelPatterns,
    ]);

/// [annotateMaterialMarkdown] 的标注结果。
///
/// [findMatchCount] 只统计在安全 Markdown 正文中实际加上查找高亮的命中次数；
/// [currentMatchHighlighted] 表示当前聚焦的查找命中是否在安全正文里实际加上了高亮；
/// [citationHighlighted] 表示引文是否在安全正文里实际加上了引用底纹（如果引文
/// 仅位于代码、公式等跳过区域，或被查找命中完全覆盖，则为 `false`）。
class MaterialHighlightResult {
  const MaterialHighlightResult({
    required this.markdown,
    required this.findMatchCount,
    required this.currentMatchHighlighted,
    required this.citationHighlighted,
  });

  final String markdown;
  final int findMatchCount;
  final bool currentMatchHighlighted;
  final bool citationHighlighted;
}

/// 在保留 Markdown 结构的前提下，为材料正文里的查找命中与引用引文插入私用区标记。
///
/// 查找命中按 [literalOccurrences] 与 raw 原文偏移对齐，因此可直接传入
/// `MaterialFindController.current?.start` 作为 [currentMatchOffset]。若正文里
/// 预先含有本模块使用的私用区控制字符，会先剔除并同步折算 [currentMatchOffset]，
/// 防止外部文本伪造高亮标记。
///
/// 跳过围栏代码块、行内代码、块级与行内公式、HTML 标签及不可展开元素、HTML
/// 实体、图片语法、链接地址与定义、脚注与引用角标、上下标语法以及行首 Markdown
/// 标记；跨行、跨表格分隔线或跨强调定界符的命中会按安全片段拆开包裹，避免破坏
/// 块级与行内语法解析。重叠优先级为：当前查找命中 > 其他查找命中 > 引用引文。
MaterialHighlightResult annotateMaterialMarkdown(
  String content, {
  String? findQuery,
  int? currentMatchOffset,
  bool requireBoundary = false,
  String? citationQuote,
}) {
  final sanitized = _stripSentinelsWithOffset(content, currentMatchOffset);
  final clean = sanitized.text;
  final mappedCurrentOffset = sanitized.offset;
  final needle = _stripSentinels(findQuery ?? '').trim();
  final cleanQuote = _stripSentinels(citationQuote ?? '').trim();

  if (clean.isEmpty || (needle.isEmpty && cleanQuote.isEmpty)) {
    return MaterialHighlightResult(
      markdown: clean,
      findMatchCount: 0,
      currentMatchHighlighted: false,
      citationHighlighted: false,
    );
  }

  final intervals = <_CandidateSpan>[];
  if (cleanQuote.isNotEmpty) {
    final range = _citationRange(clean, cleanQuote);
    if (range != null) {
      intervals.add(
        _CandidateSpan(
          start: range.$1,
          end: range.$2,
          kind: _HighlightKind.citation,
          findIndex: -1,
        ),
      );
    }
  }

  if (needle.isNotEmpty) {
    final positions = literalOccurrences(
      clean,
      needle,
      requireBoundary: requireBoundary,
    );
    for (var i = 0; i < positions.length; i++) {
      final start = positions[i];
      final end = start + needle.length;
      if (end > clean.length) continue;
      final isCurrent =
          mappedCurrentOffset != null && start == mappedCurrentOffset;
      intervals.add(
        _CandidateSpan(
          start: start,
          end: end,
          kind: isCurrent
              ? _HighlightKind.currentFind
              : _HighlightKind.otherFind,
          findIndex: i,
        ),
      );
    }
  }

  if (intervals.isEmpty) {
    return MaterialHighlightResult(
      markdown: clean,
      findMatchCount: 0,
      currentMatchHighlighted: false,
      citationHighlighted: false,
    );
  }

  final unsafe = _mergeRanges(_collectUnsafeRanges(clean));
  return _applyHighlights(clean, intervals, unsafe);
}

enum _HighlightKind {
  citation(_citationOpen, _citationClose),
  otherFind(_otherFindOpen, _otherFindClose),
  currentFind(_currentFindOpen, _currentFindClose);

  const _HighlightKind(this.open, this.close);

  final String open;
  final String close;
}

class _CandidateSpan {
  const _CandidateSpan({
    required this.start,
    required this.end,
    required this.kind,
    required this.findIndex,
  });

  final int start;
  final int end;
  final _HighlightKind kind;
  final int findIndex;
}

String _stripSentinels(String input) => input.contains(_sentinelPattern)
    ? input.replaceAll(_sentinelPattern, '')
    : input;

({String text, int? offset}) _stripSentinelsWithOffset(
  String input,
  int? offset,
) {
  if (!input.contains(_sentinelPattern)) {
    return (text: input, offset: offset);
  }
  final buffer = StringBuffer();
  int? mappedOffset = offset;
  if (offset != null && offset >= 0) {
    var removedBefore = 0;
    for (var i = 0; i < input.length; i++) {
      final code = input.codeUnitAt(i);
      final isSentinel = code >= 0xE030 && code <= 0xE035;
      if (isSentinel) {
        if (i < offset) removedBefore++;
        continue;
      }
      buffer.writeCharCode(code);
    }
    mappedOffset = offset - removedBefore;
  } else {
    buffer.write(input.replaceAll(_sentinelPattern, ''));
  }
  return (text: buffer.toString(), offset: mappedOffset);
}

/// 定位引文在原文里的区间：优先精确匹配，否则去掉空白后再映射回原文下标。
(int, int)? _citationRange(String content, String quote) {
  if (quote.isEmpty || content.isEmpty) return null;
  final exact = content.indexOf(quote);
  if (exact >= 0) return (exact, exact + quote.length);
  final target = quote.replaceAll(RegExp(r'\s+'), '');
  if (target.isEmpty) return null;
  final buffer = StringBuffer();
  final origin = <int>[];
  for (var i = 0; i < content.length; i++) {
    final char = content[i];
    if (_whitespaceCharRegex.hasMatch(char)) continue;
    buffer.write(char);
    origin.add(i);
  }
  final found = buffer.toString().indexOf(target);
  if (found < 0) return null;
  return (origin[found], origin[found + target.length - 1] + 1);
}

/// 按安全片段切分候选高亮区间，并把相邻同优先级片段合并成一对标记。
MaterialHighlightResult _applyHighlights(
  String source,
  List<_CandidateSpan> intervals,
  List<(int, int)> unsafe,
) {
  final minStart = intervals
      .map((item) => item.start)
      .reduce((a, b) => a < b ? a : b);
  final maxEnd = intervals
      .map((item) => item.end)
      .reduce((a, b) => a > b ? a : b);

  final activeUnsafe = <(int, int)>[
    for (final range in unsafe)
      if (range.$2 > minStart && range.$1 < maxEnd) range,
  ];

  final pointsSet = <int>{minStart, maxEnd};
  for (final item in intervals) {
    pointsSet.add(item.start);
    pointsSet.add(item.end);
  }
  for (final range in activeUnsafe) {
    if (range.$1 > minStart && range.$1 < maxEnd) pointsSet.add(range.$1);
    if (range.$2 > minStart && range.$2 < maxEnd) pointsSet.add(range.$2);
  }
  final points = pointsSet.toList()..sort();

  final buffer = StringBuffer();
  if (minStart > 0) buffer.write(source.substring(0, minStart));

  final highlightedFinds = <int>{};
  var currentMatchHighlighted = false;
  var citationHighlighted = false;
  var unsafeCursor = 0;
  // 引文至多一段，若有则在首位。literalOccurrences 的命中有序且互不重叠，
  // 逐段前移即可，避免密集命中时每个分界点都重新扫描整页。
  final citation = intervals.first.kind == _HighlightKind.citation
      ? intervals.first
      : null;
  var findCursor = citation == null ? 0 : 1;

  _HighlightKind? pendingKind;
  int? pendingStart;
  int? pendingEnd;
  final pendingFinds = <int>{};

  void flushPending() {
    if (pendingKind == null || pendingStart == null || pendingEnd == null) {
      return;
    }
    var emitStart = pendingStart!;
    final emitEnd = pendingEnd!;
    // 跨行引文在新行开头留出缩进空白，避免底纹与下划线压在行首缩进上。
    if (emitStart > 0 &&
        (source.codeUnitAt(emitStart - 1) == 0x0A ||
            source.codeUnitAt(emitStart - 1) == 0x0D)) {
      while (emitStart < emitEnd &&
          (source.codeUnitAt(emitStart) == 0x20 ||
              source.codeUnitAt(emitStart) == 0x09)) {
        emitStart++;
      }
      if (emitStart > pendingStart!) {
        buffer.write(source.substring(pendingStart!, emitStart));
      }
    }
    final slice = source.substring(emitStart, emitEnd);
    if (slice.trim().isEmpty) {
      buffer.write(slice);
    } else {
      buffer
        ..write(pendingKind!.open)
        ..write(slice)
        ..write(pendingKind!.close);
      if (pendingKind == _HighlightKind.citation) {
        citationHighlighted = true;
      } else {
        if (pendingKind == _HighlightKind.currentFind) {
          currentMatchHighlighted = true;
        }
        highlightedFinds.addAll(pendingFinds);
      }
    }
    pendingKind = null;
    pendingStart = null;
    pendingEnd = null;
    pendingFinds.clear();
  }

  for (var i = 0; i < points.length - 1; i++) {
    final start = points[i];
    final end = points[i + 1];
    if (end <= start) continue;

    while (unsafeCursor < activeUnsafe.length &&
        activeUnsafe[unsafeCursor].$2 <= start) {
      unsafeCursor++;
    }
    final isUnsafe =
        unsafeCursor < activeUnsafe.length &&
        activeUnsafe[unsafeCursor].$1 <= start &&
        activeUnsafe[unsafeCursor].$2 >= end;

    if (isUnsafe) {
      flushPending();
      buffer.write(source.substring(start, end));
      continue;
    }

    while (findCursor < intervals.length &&
        intervals[findCursor].end <= start) {
      findCursor++;
    }
    _CandidateSpan? winner;
    if (findCursor < intervals.length && intervals[findCursor].start <= start) {
      winner = intervals[findCursor];
    } else if (citation != null &&
        citation.start <= start &&
        citation.end >= end) {
      winner = citation;
    }

    if (winner == null) {
      flushPending();
      buffer.write(source.substring(start, end));
      continue;
    }

    if (pendingKind == winner.kind && pendingEnd == start) {
      pendingEnd = end;
      if (winner.findIndex >= 0) pendingFinds.add(winner.findIndex);
    } else {
      flushPending();
      pendingKind = winner.kind;
      pendingStart = start;
      pendingEnd = end;
      if (winner.findIndex >= 0) pendingFinds.add(winner.findIndex);
    }
  }
  flushPending();
  if (maxEnd < source.length) buffer.write(source.substring(maxEnd));

  return MaterialHighlightResult(
    markdown: buffer.toString(),
    findMatchCount: highlightedFinds.length,
    currentMatchHighlighted: currentMatchHighlighted,
    citationHighlighted: citationHighlighted,
  );
}

List<(int, int)> _mergeRanges(List<(int, int)> ranges) {
  if (ranges.length <= 1) return ranges;
  ranges.sort((a, b) {
    final byStart = a.$1.compareTo(b.$1);
    return byStart != 0 ? byStart : a.$2.compareTo(b.$2);
  });
  final merged = <(int, int)>[ranges.first];
  for (var i = 1; i < ranges.length; i++) {
    final current = ranges[i];
    if (current.$1 >= current.$2) continue;
    final last = merged.last;
    if (current.$1 <= last.$2) {
      if (current.$2 > last.$2) {
        merged[merged.length - 1] = (last.$1, current.$2);
      }
    } else {
      merged.add(current);
    }
  }
  return merged;
}

/// 收集所有不可插入高亮标记的原文区间（块级跳过区域 + 行内语法与分隔符）。
List<(int, int)> _collectUnsafeRanges(String source) {
  final ranges = <(int, int)>[];
  final n = source.length;
  final blockRanges = <(int, int)>[];
  final lines = <({int start, int end, String text})>[];

  var lineStart = 0;
  while (lineStart < n) {
    var lf = source.indexOf('\n', lineStart);
    final lineEnd = lf == -1 ? n : lf;
    final contentEnd =
        lineEnd > lineStart && source.codeUnitAt(lineEnd - 1) == 0x0D
        ? lineEnd - 1
        : lineEnd;
    lines.add((
      start: lineStart,
      end: contentEnd,
      text: source.substring(lineStart, contentEnd),
    ));
    if (contentEnd < lineEnd) {
      ranges.add((contentEnd, lineEnd));
    }
    if (lf != -1) {
      ranges.add((lf, lf + 1));
      lineStart = lf + 1;
    } else {
      break;
    }
  }

  // 第一遍：按行识别围栏代码块、多行块级公式、管道表格与行首语法前缀。
  MarkdownFence? fence;
  int? fenceStart;
  var fenceQuoteDepth = 0;
  int? bracketMathStart;
  int? dollarMathStart;
  final pipeTableRows = <int>{};

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final text = line.text;
    final quoteDepth = _quoteDepth(text);
    final unquoted = _stripLeadingQuotes(text);
    final trimmed = unquoted.trimLeft();

    if (fence != null) {
      if (quoteDepth < fenceQuoteDepth) {
        blockRanges.add((fenceStart!, line.start > 0 ? line.start - 1 : 0));
        fence = null;
      } else if (closesFence(unquoted, fence)) {
        blockRanges.add((fenceStart!, line.end));
        fence = null;
        continue;
      } else {
        continue;
      }
    }

    if (bracketMathStart != null) {
      if (trimmed.contains(r'\]')) {
        blockRanges.add((bracketMathStart, line.end));
        bracketMathStart = null;
      }
      continue;
    }

    if (dollarMathStart != null) {
      final closePos = unquoted.indexOf(r'$$');
      if (closePos >= 0) {
        final offsetInLine = text.length - unquoted.length + closePos + 2;
        blockRanges.add((dollarMathStart, line.start + offsetInLine));
        dollarMathStart = null;
      }
      continue;
    }

    final opens = openingFence(unquoted);
    if (opens != null) {
      fence = opens;
      fenceStart = line.start;
      fenceQuoteDepth = quoteDepth;
      continue;
    }

    if (trimmed.startsWith(r'\[')) {
      if (trimmed.contains(r'\]')) {
        final relStart = text.indexOf(r'\[');
        final relEnd = text.indexOf(r'\]', relStart + 2);
        blockRanges.add((line.start + relStart, line.start + relEnd + 2));
      } else {
        bracketMathStart = line.start;
      }
      continue;
    }

    if (trimmed.startsWith(r'$$')) {
      final relStart = text.indexOf(r'$$');
      final relClose = text.indexOf(r'$$', relStart + 2);
      if (relClose >= 0) {
        blockRanges.add((line.start + relStart, line.start + relClose + 2));
      } else {
        dollarMathStart = line.start + relStart;
      }
      continue;
    }

    // 管道表格识别：分隔行与其上方表头行、下方连续数据行。
    if (_pipeDelimiterRowRegex.hasMatch(unquoted)) {
      ranges.add((line.start, line.end));
      if (i > 0 && _containsUnescapedPipe(lines[i - 1].text)) {
        pipeTableRows.add(i - 1);
      }
      var next = i + 1;
      while (next < lines.length) {
        final nextUnquoted = _stripLeadingQuotes(lines[next].text);
        if (nextUnquoted.trim().isEmpty ||
            !_containsUnescapedPipe(nextUnquoted)) {
          break;
        }
        pipeTableRows.add(next);
        next++;
      }
      continue;
    }

    _collectLinePrefixRanges(line.start, text, ranges);
  }

  if (fence != null && fenceStart != null) {
    blockRanges.add((fenceStart, n));
  }
  if (bracketMathStart != null) {
    blockRanges.add((bracketMathStart, n));
  }
  if (dollarMathStart != null) {
    // 未闭合的 `$$` 只保护分隔符本身，避免吞没页尾剩余正文。
    ranges.add((dollarMathStart, (dollarMathStart + 2).clamp(0, n)));
  }

  ranges.addAll(blockRanges);
  final mergedBlocks = _mergeRanges(blockRanges);

  // 管道表格行内的竖线仅作切分边界，单元格文字保持可高亮。
  for (final rowIndex in pipeTableRows) {
    final row = lines[rowIndex];
    final text = row.text;
    for (var j = 0; j < text.length; j++) {
      if (text.codeUnitAt(j) == 0x7C /* | */ && !_isEscaped(text, j)) {
        ranges.add((row.start + j, row.start + j + 1));
      }
    }
  }

  // 第二遍：跳过块级保护区，扫描行内代码、行内公式、HTML、链接/图片与内联定界符。
  _collectInlineUnsafeRanges(source, mergedBlocks, ranges);
  return ranges;
}

void _collectLinePrefixRanges(
  int lineStart,
  String text,
  List<(int, int)> ranges,
) {
  if (_horizontalRuleRegex.hasMatch(text) ||
      _setextUnderlineRegex.hasMatch(text) ||
      _containerCloseRegex.hasMatch(text) ||
      _linkDefLineRegex.hasMatch(text)) {
    ranges.add((lineStart, lineStart + text.length));
    return;
  }

  var cursor = 0;
  while (cursor < text.length) {
    final rest = text.substring(cursor);
    final quote = _blockquotePrefixRegex.matchAsPrefix(rest);
    if (quote != null) {
      ranges.add((lineStart + cursor, lineStart + cursor + quote.end));
      cursor += quote.end;
      continue;
    }
    break;
  }

  final afterQuote = text.substring(cursor);
  final heading = _atxHeadingPrefixRegex.matchAsPrefix(afterQuote);
  if (heading != null) {
    ranges.add((lineStart + cursor, lineStart + cursor + heading.end));
    final suffix = _atxHeadingSuffixRegex.firstMatch(afterQuote);
    if (suffix != null && suffix.start >= heading.end) {
      ranges.add((lineStart + cursor + suffix.start, lineStart + text.length));
    }
    return;
  }

  final containerOpen = _containerOpenPrefixRegex.matchAsPrefix(afterQuote);
  if (containerOpen != null) {
    ranges.add((lineStart + cursor, lineStart + cursor + containerOpen.end));
    return;
  }

  final footnoteDef = _footnoteDefPrefixRegex.matchAsPrefix(afterQuote);
  if (footnoteDef != null) {
    ranges.add((lineStart + cursor, lineStart + cursor + footnoteDef.end));
    return;
  }

  final listMatch =
      _unorderedListPrefixRegex.matchAsPrefix(afterQuote) ??
      _orderedListPrefixRegex.matchAsPrefix(afterQuote) ??
      _bareTaskPrefixRegex.matchAsPrefix(afterQuote);
  if (listMatch != null) {
    ranges.add((lineStart + cursor, lineStart + cursor + listMatch.end));
  }
}

void _collectInlineUnsafeRanges(
  String source,
  List<(int, int)> blocks,
  List<(int, int)> ranges,
) {
  final n = source.length;
  var i = 0;
  var blockIndex = 0;
  var paragraphEndAt = -1;

  while (i < n) {
    while (blockIndex < blocks.length && blocks[blockIndex].$2 <= i) {
      blockIndex++;
    }
    if (blockIndex < blocks.length && i >= blocks[blockIndex].$1) {
      i = blocks[blockIndex].$2;
      continue;
    }
    final nextBlock = blockIndex < blocks.length ? blocks[blockIndex].$1 : n;
    final code = source.codeUnitAt(i);

    // 换行已在第一遍收集。
    if (code == 0x0A || code == 0x0D) {
      i++;
      continue;
    }

    // 反斜杠转义、`\(...\)` 与 `\[...\]`。
    if (code == 0x5C /* \ */ && i + 1 < nextBlock) {
      final next = source.codeUnitAt(i + 1);
      if (next == 0x28 /* ( */ || next == 0x5B /* [ */ ) {
        final closeToken = next == 0x28 ? r'\)' : r'\]';
        final close = source.indexOf(closeToken, i + 2);
        if (close >= 0 && close < nextBlock) {
          ranges.add((i, close + 2));
          i = close + 2;
          continue;
        }
      }
      if (_isAsciiPunctuation(next)) {
        ranges.add((i, i + 2));
        i += 2;
        continue;
      }
    }

    // 行内代码（匹配等长反引号串，不跨空行）。
    if (code == 0x60 /* ` */ ) {
      if (i > paragraphEndAt) {
        paragraphEndAt = _paragraphEnd(source, i, nextBlock);
      }
      final run = _charRun(source, i, 0x60);
      final close = _findCodeClose(source, i + run, run, paragraphEndAt);
      if (close >= 0) {
        ranges.add((i, close + run));
        i = close + run;
      } else {
        ranges.add((i, i + run));
        i += run;
      }
      continue;
    }

    // `$$...$$` 行内位置或 `$...$` 行内公式。
    if (code == 0x24 /* $ */ ) {
      if (i + 1 < nextBlock && source.codeUnitAt(i + 1) == 0x24) {
        final close = source.indexOf(r'$$', i + 2);
        if (close >= 0 && close < nextBlock) {
          ranges.add((i, close + 2));
          i = close + 2;
        } else {
          ranges.add((i, i + 2));
          i += 2;
        }
        continue;
      }
      final inlineEnd = _findInlineDollarEnd(source, i, nextBlock);
      if (inlineEnd >= 0) {
        ranges.add((i, inlineEnd));
        i = inlineEnd;
        continue;
      }
    }

    // HTML 注释、CDATA、不可展开元素与普通标签。
    if (code == 0x3C /* < */ ) {
      if (source.startsWith('<!--', i)) {
        final match = _htmlCommentRegex.matchAsPrefix(source, i);
        if (match != null) {
          final end = match.end < nextBlock ? match.end : nextBlock;
          ranges.add((i, end));
          i = end;
          continue;
        }
      }
      if (source.startsWith('<![CDATA[', i)) {
        final match = _htmlCdataRegex.matchAsPrefix(source, i);
        if (match != null) {
          final end = match.end < nextBlock ? match.end : nextBlock;
          ranges.add((i, end));
          i = end;
          continue;
        }
      }
      final openTag = _htmlOpenTagNameRegex.matchAsPrefix(source, i);
      if (openTag != null && openTag.end <= nextBlock) {
        final tagName = openTag.group(1)!.toLowerCase();
        final selfClosing = source
            .substring(i, openTag.end)
            .trimRight()
            .endsWith('/>');
        if (!selfClosing && _opaqueHtmlElements.contains(tagName)) {
          final closeRegex = RegExp('</$tagName\\s*>', caseSensitive: false);
          final closeMatch = closeRegex.firstMatch(
            source.substring(openTag.end),
          );
          final end = closeMatch == null
              ? nextBlock
              : (openTag.end + closeMatch.end).clamp(openTag.end, nextBlock);
          ranges.add((i, end));
          i = end;
          continue;
        }
      }
      final tagMatch = _htmlTagRegex.matchAsPrefix(source, i);
      if (tagMatch != null && tagMatch.end <= nextBlock) {
        ranges.add((i, tagMatch.end));
        i = tagMatch.end;
        continue;
      }
    }

    // HTML 实体。
    if (code == 0x26 /* & */ ) {
      final entity = _htmlEntityRegex.matchAsPrefix(source, i);
      if (entity != null && entity.end <= nextBlock) {
        ranges.add((i, entity.end));
        i = entity.end;
        continue;
      }
    }

    // Markdown 图片 `![alt](url)` 整体跳过，避免破坏 alt 或地址。
    if (code == 0x21 /* ! */ &&
        i + 1 < nextBlock &&
        source.codeUnitAt(i + 1) == 0x5B /* [ */ ) {
      final altClose = _findClosingBracket(source, i + 1, nextBlock);
      if (altClose >= 0 &&
          altClose + 1 < nextBlock &&
          source.codeUnitAt(altClose + 1) == 0x28 /* ( */ ) {
        final destEnd = _findClosingParen(source, altClose + 1, nextBlock);
        if (destEnd >= 0) {
          ranges.add((i, destEnd));
          i = destEnd;
          continue;
        }
      }
    }

    // 脚注引用 `[^1]` 与引用角标 `[1]` 整体跳过。
    if (code == 0x5B /* [ */ ) {
      final footnote = _footnoteRefRegex.matchAsPrefix(source, i);
      if (footnote != null && footnote.end <= nextBlock) {
        ranges.add((i, footnote.end));
        i = footnote.end;
        continue;
      }
      final sourceTag = _sourceTagRefRegex.matchAsPrefix(source, i);
      if (sourceTag != null && sourceTag.end <= nextBlock) {
        ranges.add((i, sourceTag.end));
        i = sourceTag.end;
        continue;
      }
      // Markdown 链接 `[label](url)`：保护 `[` 与 `](url)`，保留 label 可高亮。
      final labelClose = _findClosingBracket(source, i, nextBlock);
      if (labelClose >= 0 &&
          labelClose + 1 < nextBlock &&
          source.codeUnitAt(labelClose + 1) == 0x28 /* ( */ ) {
        final destEnd = _findClosingParen(source, labelClose + 1, nextBlock);
        if (destEnd >= 0) {
          ranges.add((i, i + 1));
          ranges.add((labelClose, destEnd));
          i++;
          continue;
        }
      }
    }

    // 单独出现的 `](...)`（例如跨段或嵌套结构）。
    if (code == 0x5D /* ] */ &&
        i + 1 < nextBlock &&
        source.codeUnitAt(i + 1) == 0x28 /* ( */ ) {
      final destEnd = _findClosingParen(source, i + 1, nextBlock);
      if (destEnd >= 0) {
        ranges.add((i, destEnd));
        i = destEnd;
        continue;
      }
    }

    // 上标 `^...^` 与下标 `~...~` 内部不走扩展模式展开，整体跳过。
    if (code == 0x5E /* ^ */ ) {
      final sup = _superscriptRegex.matchAsPrefix(source, i);
      if (sup != null &&
          sup.end <= nextBlock &&
          _matchPrefixSafe(source, i, _superscriptRegex)) {
        ranges.add((i, sup.end));
        i = sup.end;
        continue;
      }
    }
    if (code == 0x7E /* ~ */ ) {
      final sub = _subscriptRegex.matchAsPrefix(source, i);
      if (sub != null &&
          sub.end <= nextBlock &&
          _matchPrefixSafe(source, i, _subscriptRegex)) {
        ranges.add((i, sub.end));
        i = sub.end;
        continue;
      }
    }

    // 成对行内定界符仅作切分边界，避免跨定界符包裹而拆散成对标记。
    if (code == 0x2A /* * */ || code == 0x5F /* _ */ ) {
      final run = _charRun(source, i, code);
      if (run >= 2) {
        ranges.add((i, i + run));
        i += run;
        continue;
      }
      final prevSpace = i == 0 || _isSpace(source.codeUnitAt(i - 1));
      final nextSpace = i + 1 >= n || _isSpace(source.codeUnitAt(i + 1));
      final snakeCase =
          code == 0x5F &&
          i > 0 &&
          i + 1 < n &&
          _isWordChar(source.codeUnitAt(i - 1)) &&
          _isWordChar(source.codeUnitAt(i + 1));
      if (!snakeCase && !(prevSpace && nextSpace)) {
        ranges.add((i, i + 1));
      }
      i++;
      continue;
    }

    if ((code == 0x7E /* ~ */ || code == 0x3D /* = */ ) &&
        i + 1 < nextBlock &&
        source.codeUnitAt(i + 1) == code) {
      final run = _charRun(source, i, code);
      ranges.add((i, i + run));
      i += run;
      continue;
    }

    i++;
  }
}

bool _matchPrefixSafe(String source, int index, RegExp regex) {
  final match = regex.matchAsPrefix(source, index);
  if (match == null) return false;
  // 与原正则里的后行断言一致：避免把 `~~x~~` 或 `[^1]^` 误当上下标。
  if (index == 0) return true;
  final prev = source.codeUnitAt(index - 1);
  if (source.codeUnitAt(index) == 0x5E) {
    return prev != 0x5B && prev != 0x5E;
  }
  return prev != 0x7E;
}

int _quoteDepth(String line) {
  var depth = 0;
  var i = 0;
  while (i < line.length) {
    while (i < line.length &&
        (line.codeUnitAt(i) == 0x20 || line.codeUnitAt(i) == 0x09)) {
      i++;
    }
    if (i < line.length && line.codeUnitAt(i) == 0x3E /* > */ ) {
      depth++;
      i++;
    } else {
      break;
    }
  }
  return depth;
}

String _stripLeadingQuotes(String line) {
  var i = 0;
  while (i < line.length) {
    var j = i;
    while (j < line.length &&
        (line.codeUnitAt(j) == 0x20 || line.codeUnitAt(j) == 0x09)) {
      j++;
    }
    if (j < line.length && line.codeUnitAt(j) == 0x3E /* > */ ) {
      i = j + 1;
      if (i < line.length &&
          (line.codeUnitAt(i) == 0x20 || line.codeUnitAt(i) == 0x09)) {
        i++;
      }
    } else {
      break;
    }
  }
  return i == 0 ? line : line.substring(i);
}

bool _containsUnescapedPipe(String line) {
  for (var i = 0; i < line.length; i++) {
    if (line.codeUnitAt(i) == 0x7C /* | */ && !_isEscaped(line, i)) {
      return true;
    }
  }
  return false;
}

bool _isEscaped(String text, int index) {
  var backslashes = 0;
  for (var i = index - 1; i >= 0 && text.codeUnitAt(i) == 0x5C; i--) {
    backslashes++;
  }
  return backslashes.isOdd;
}

int _charRun(String source, int start, int codeUnit) {
  var run = 0;
  while (start + run < source.length &&
      source.codeUnitAt(start + run) == codeUnit) {
    run++;
  }
  return run;
}

int _paragraphEnd(String source, int start, int limit) {
  var i = start;
  while (i < limit) {
    final nl = source.indexOf('\n', i);
    if (nl < 0 || nl >= limit) return limit;
    var j = nl + 1;
    while (j < limit &&
        (source.codeUnitAt(j) == 0x20 ||
            source.codeUnitAt(j) == 0x09 ||
            source.codeUnitAt(j) == 0x0D)) {
      j++;
    }
    if (j >= limit || source.codeUnitAt(j) == 0x0A) {
      return nl;
    }
    i = j;
  }
  return limit;
}

int _findCodeClose(String source, int from, int run, int limit) {
  var i = from;
  while (i < limit) {
    final tick = source.indexOf('`', i);
    if (tick < 0 || tick >= limit) return -1;
    final foundRun = _charRun(source, tick, 0x60);
    if (foundRun == run && tick + foundRun <= limit) {
      return tick;
    }
    i = tick + foundRun;
  }
  return -1;
}

int _findInlineDollarEnd(String source, int start, int limit) {
  if (start + 1 >= limit) return -1;
  if (_isSpace(source.codeUnitAt(start + 1))) return -1;
  var j = start + 1;
  while (j < limit) {
    final ch = source.codeUnitAt(j);
    if (ch == 0x0A || ch == 0x0D) return -1;
    if (ch == 0x5C /* \ */ && j + 1 < limit) {
      j += 2;
      continue;
    }
    if (ch == 0x24 /* $ */ ) {
      if (!_isSpace(source.codeUnitAt(j - 1)) &&
          (j + 1 >= limit || source.codeUnitAt(j + 1) != 0x24)) {
        return j + 1;
      }
      return -1;
    }
    j++;
  }
  return -1;
}

int _findClosingBracket(String source, int openIndex, int limit) {
  var depth = 0;
  for (var i = openIndex; i < limit; i++) {
    final ch = source.codeUnitAt(i);
    if (ch == 0x0A || ch == 0x0D) return -1;
    if (ch == 0x5C && i + 1 < limit) {
      i++;
      continue;
    }
    if (ch == 0x5B) {
      depth++;
    } else if (ch == 0x5D) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

int _findClosingParen(String source, int openIndex, int limit) {
  var depth = 0;
  for (var i = openIndex; i < limit; i++) {
    final ch = source.codeUnitAt(i);
    if (ch == 0x0A || ch == 0x0D) return -1;
    if (ch == 0x5C && i + 1 < limit) {
      i++;
      continue;
    }
    if (ch == 0x28) {
      depth++;
    } else if (ch == 0x29) {
      depth--;
      if (depth == 0) return i + 1;
    }
  }
  return -1;
}

bool _isSpace(int code) =>
    code == 0x20 ||
    code == 0x09 ||
    code == 0x0A ||
    code == 0x0D ||
    code == 0x0C;

bool _isWordChar(int code) =>
    (code >= 0x30 && code <= 0x39) ||
    (code >= 0x41 && code <= 0x5A) ||
    (code >= 0x61 && code <= 0x7A) ||
    code == 0x5F;

bool _isAsciiPunctuation(int code) =>
    (code >= 0x21 && code <= 0x2F) ||
    (code >= 0x3A && code <= 0x40) ||
    (code >= 0x5B && code <= 0x60) ||
    (code >= 0x7B && code <= 0x7E);

InlineSpan _buildMaterialHighlightSpan(
  BuildContext context,
  RegExpMatch match,
  TextStyle style,
) {
  final raw = match.group(0) ?? '';
  if (raw.length <= 4) return TextSpan(text: raw, style: style);
  final inner = raw.substring(2, raw.length - 2);
  final highlight =
      (GptMarkdownTheme.of(context).styleSheet.highlight ??
              const HighlightStyle())
          .resolve(Theme.of(context).colorScheme);
  final highlightStyle = style.copyWith(
    backgroundColor: highlight.backgroundColor,
    color: highlight.color ?? style.color,
  );
  if (!_highlightInnerHint.hasMatch(inner)) {
    return TextSpan(text: inner, style: highlightStyle);
  }
  final rendered = PlusparseRenderer.render(
    context,
    inner,
    GptMarkdownConfig(
      style: highlightStyle,
      html: true,
      htmlTags: zhixinMaterialHtmlTags,
      inlinePatterns: _materialHighlightInnerPatterns,
    ),
    inlineOnly: true,
  );
  return TextSpan(children: rendered, style: highlightStyle);
}

/// 正文与 Markdown 共用的当前命中，阅读页按排版后的实际行位置滚动。
class MaterialCurrentMatchSpan extends TextSpan {
  const MaterialCurrentMatchSpan({required super.text, required super.style});
}

/// 取实际排版后的命中行。讨论只查当前消息，材料页只查当前页的正文。
double? currentMatchTop(RenderObject root, {required RenderObject viewport}) {
  double? top;
  void visit(RenderObject node) {
    if (top != null) return;
    if (node is RenderParagraph && node.hasSize) {
      var cursor = 0;
      node.text.visitChildren((span) {
        final end = cursor + (span is TextSpan ? span.text?.length ?? 0 : 1);
        if (span is MaterialCurrentMatchSpan) {
          final box = node
              .getBoxesForSelection(
                TextSelection(baseOffset: cursor, extentOffset: end),
              )
              .firstOrNull;
          if (box != null) {
            top = node.localToGlobal(Offset(0, box.top), ancestor: viewport).dy;
            return false;
          }
        }
        cursor = end;
        return true;
      });
    }
    node.visitChildren(visit);
  }

  visit(root);
  return top;
}

InlineSpan _buildCurrentFindSpan(
  BuildContext context,
  RegExpMatch match,
  TextStyle style,
) {
  final colors = context.zhixin.colors;
  return MaterialCurrentMatchSpan(
    text: match.group(1) ?? '',
    style: style.copyWith(
      backgroundColor: colors.attentionContainer,
      color: colors.onAttentionContainer,
    ),
  );
}

InlineSpan _buildOtherFindSpan(
  BuildContext context,
  RegExpMatch match,
  TextStyle style,
) {
  final colors = context.zhixin.colors;
  return TextSpan(
    text: match.group(1) ?? '',
    style: style.copyWith(
      backgroundColor: colors.primaryContainer,
      color: colors.onSurface,
    ),
  );
}

InlineSpan _buildCitationSpan(
  BuildContext context,
  RegExpMatch match,
  TextStyle style,
) {
  final colors = context.zhixin.colors;
  return TextSpan(
    text: match.group(1) ?? '',
    style: style.copyWith(
      backgroundColor: colors.primarySoft,
      decoration: TextDecoration.underline,
      decorationColor: colors.primary,
      decorationThickness: 1.5,
    ),
  );
}

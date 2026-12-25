/// 只用于排版，不推断入库边界。所有编号都来自原文。
enum QuestionBlockKind {
  paragraph,
  literal,
  part,
  choice,
  passage,
  bank,
  speaker,
  field,
  rich,
}

class QuestionBlock {
  const QuestionBlock(this.kind, this.text, {this.marker = ''});

  final QuestionBlockKind kind;
  final String text;
  final String marker;
}

abstract final class QuestionBlocks {
  static final _part = RegExp(
    r'^([（(](?:\d{1,3}|[一二三四五六七八九十]+|[a-h])[）)]|\d{1,3}[）)]|[a-h][）)]|[①-⑳]|第[一二三四五六七八九十\d]+[问题]|[一二三四五六七八九十]+、|\d{1,3}[.．、](?!\d))\s*(.*)$',
  );
  static final _inline = RegExp(
    r'[？?：:。][ \t　]*(?=(?:[（(][AＡ][)）]|[AＡ][.．、)）]))',
  );
  static final _choices = RegExp(
    r'(?:^|[ \t　]+)([（(][A-HＡ-Ｈ][)）]|[A-HＡ-Ｈ][.．、)）])\s*(?=\S)',
  );
  static final _protected = RegExp(
    r'`[^`]*`|\$\$.*?\$\$|\$[^$]*\$|\\\(.*?\\\)|\\\[.*?\\\]',
  );
  static final _passage = RegExp(
    r'^(?:【(?:材料[一二三四五六七八九十\d]*|原文|阅读材料|资料|背景|节选)】|(?:材料[一二三四五六七八九十\d]*|原文|阅读材料|资料|背景|节选)(?:[：:]|\s+|$))\s*',
  );
  static final _field = RegExp(
    r'^(?:【(?:单选题?|多选题?|不定项选择题?|判断题?|填空题?|连线题?|配对题?|排序题?|改错题?|计算题?|证明题?|简答题?|作文|翻译|完形填空|阅读理解)】|(?:已知|求证|求解|假设|条件|结论|设问|问题|要求|任务|提示|注释|注|实验目的|实验步骤|实验现象|实验数据|输入描述|输出描述|输入样例|输出样例|样例输入|样例输出|数据范围|写作要求|图[一二三四五六七八九十\d]+|表[一二三四五六七八九十\d]+)[：:])\s*',
  );
  static final _bank = RegExp(
    r'^(?:词库|备选词|选词填空|备选项|Word bank)[：:]\s*',
    caseSensitive: false,
  );
  static final _speaker = RegExp(
    r'^(?:[A-ZＡ-Ｚ]|甲|乙|丙|丁|老师|学生|旁白|[A-Z][a-z]{1,14})[：:](?![\\/])\s*',
  );
  static final _labels = {
    QuestionBlockKind.passage: _passage,
    QuestionBlockKind.bank: _bank,
    QuestionBlockKind.field: _field,
    QuestionBlockKind.speaker: _speaker,
  };
  static ({QuestionBlockKind kind, RegExpMatch match})? _label(String line) {
    for (final entry in _labels.entries) {
      final m = entry.value.firstMatch(line);
      if (m != null) return (kind: entry.key, match: m);
    }
    return null;
  }

  static final _fence = RegExp(r'^(~{3,}|`{3,}|\$\$|\\\[)');
  static final _divider = RegExp(
    r'^\|?\s*:?-{2,}:?\s*(?:\|\s*:?-{2,}:?\s*)+\|?$',
  );
  static final _rich = RegExp(
    r'\$[^$\n]+\$|\\[([]|`[^`]+`|\*\*.+?\*\*|^#{1,6} |^\s*> ',
    multiLine: true,
  );

  static bool hasMarkup(String text) => _rich.hasMatch(text);

  /// 只拆出从行首开始、标号连续的选项。公式、代码里的字母不作为分界。
  static List<QuestionBlock> _optionLine(String line, String masked) {
    final matches = _choices.allMatches(masked).toList();
    if (matches.isEmpty || matches.first.start != 0) return const [];
    int value(String marker) => marker.codeUnitAt(marker.length == 3 ? 1 : 0);
    final result = <QuestionBlock>[];
    var previous = 0;
    for (final (index, match) in matches.indexed) {
      final marker = match[1]!;
      if (index > 0 && value(marker) != previous + 1) return const [];
      final end = index + 1 < matches.length
          ? matches[index + 1].start
          : line.length;
      final content = line.substring(match.end, end).trimRight();
      result.add(
        QuestionBlock(QuestionBlockKind.choice, content, marker: marker),
      );
      previous = value(marker);
    }
    return result;
  }

  static List<QuestionBlock> parse(String stem) {
    final source = stem.replaceAll('\r\n', '\n').split('\n');
    final result = <QuestionBlock>[];
    final lines = <String>[];
    var kind = QuestionBlockKind.paragraph;
    var marker = '';
    void flush() {
      final content = lines.join('\n').trimRight();
      if (content.isNotEmpty || marker.isNotEmpty) {
        result.add(QuestionBlock(kind, content, marker: marker));
      }
      lines.clear();
      kind = QuestionBlockKind.paragraph;
      marker = '';
    }

    for (var i = 0; i < source.length; i++) {
      final raw = source[i];
      final line = raw.trim();
      if (line.isEmpty) {
        flush();
        continue;
      }

      final start = _fence.firstMatch(line)?[1];
      if (start != null) {
        flush();
        final end = start == r'\[' ? r'\]' : start;
        final begin = i;
        final code = start.startsWith('`') || start.startsWith('~');
        var closed = !code && line.substring(start.length).endsWith(end);
        while (!closed && i + 1 < source.length) {
          final next = source[++i].trim();
          closed = code
              ? next.startsWith(end) && next.replaceAll(end[0], '').isEmpty
              : next.endsWith(end);
        }
        result.add(
          QuestionBlock(
            closed ? QuestionBlockKind.rich : QuestionBlockKind.literal,
            source.sublist(begin, i + 1).join('\n'),
          ),
        );
        continue;
      }
      if (line.contains('|') &&
          i + 1 < source.length &&
          _divider.hasMatch(source[i + 1].trim())) {
        flush();
        final begin = i;
        i++;
        while (i + 1 < source.length && source[i + 1].contains('|')) {
          i++;
        }
        result.add(
          QuestionBlock(
            QuestionBlockKind.rich,
            source.sublist(begin, i + 1).join('\n'),
          ),
        );
        continue;
      }

      // 用等长占位串查找选项位置，显示时仍截取原文。
      final masked = line.replaceAllMapped(
        _protected,
        (m) => 'x' * (m.end - m.start),
      );
      final inline = _inline.firstMatch(masked);
      if (inline != null) {
        final nested = _optionLine(
          line.substring(inline.end),
          masked.substring(inline.end),
        );
        if (nested.length > 1) {
          flush();
          final intro = line.substring(0, inline.start + 1).trimRight();
          final prefix = _part.firstMatch(intro);
          result.add(
            prefix == null
                ? QuestionBlock(QuestionBlockKind.paragraph, intro)
                : QuestionBlock(
                    QuestionBlockKind.part,
                    prefix[2]!,
                    marker: prefix[1]!,
                  ),
          );
          result.addAll(nested);
          continue;
        }
      }
      final options = _optionLine(line, masked);
      if (options.isNotEmpty) {
        flush();
        result.addAll(options);
        continue;
      }
      final part = _part.firstMatch(line);
      if (part != null) {
        flush();
        kind = QuestionBlockKind.part;
        marker = part[1]!;
        if (part[2]!.isNotEmpty) lines.add(part[2]!);
        continue;
      }
      final label = _label(line);
      if (label != null) {
        flush();
        kind = label.kind;
        marker = label.match[0]!.trim();
        if (label.match.end < line.length) {
          lines.add(line.substring(label.match.end));
        }
        if (kind == QuestionBlockKind.bank && lines.isNotEmpty) flush();
        continue;
      }
      lines.add(raw);
    }
    flush();
    return result;
  }
}

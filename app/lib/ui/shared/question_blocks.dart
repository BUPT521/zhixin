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
  static const _roman = r'(?:X(?:IV|V|I{1,3})?|IX|IV|VI{0,3}|I{1,3})';
  static final _letters = '$_roman|${_roman.toLowerCase()}|[a-o]';
  static final _part = RegExp(
    r'^('
    r'[（(](?:\d{1,3}|[一二三四五六七八九十百]{1,3}|'
    '$_letters'
    r')[）)](?!式|中的|所示)'
    r'|(?:\[[a-o]\](?![(\[])|【[a-o]】)'
    '|(?:$_letters)'
    r'[.．、)）](?![A-Za-z0-9_])'
    r'|[①-⑳]|第[一二三四五六七八九十\d]+[问步题](?![：:中的与和]|所示|所给|给出)'
    r'|[一二三四五六七八九十百]{1,3}[、.．]|\d{1,3}(?:[.．](?!\d|[a-zA-Z_]\w*$)|[、)）](?!\d)))\s*(.*)$',
  );
  static final _romanPair = RegExp(r'^(?:II[.．、)）]|[（(]II[）)])');
  static const _firstChoice = r'[（(][AＡ][)）]|\[[AＡ]\]|【[AＡ]】|[AＡ][.．、)）]';
  static final _inline = RegExp(
    r'(?:[？?：:。]|\.(?=[ \t　])|（[ \t　]*）|\([ \t　]+\)|[_＿]{2,})[ \t　]*'
    '(?=$_firstChoice)',
  );
  static final _choices = RegExp(
    r'(?:^|[ \t　]+|(?<=[\u3400-\u9fff0-9）】\uFFFC]))'
    r'([（(][A-OＡ-Ｏ][)）]|\[[A-OＡ-Ｏ]\](?![(\[])|【[A-OＡ-Ｏ]】|[A-OＡ-Ｏ][.．、)）](?!_+[a-zA-Z]))\s*(?=\S)',
  );
  static final _protected = RegExp(
    r'`[^`]*`|\$\$.*?\$\$|\$[^$]*\$|\\\(.*?\\\)|\\\[.*?\\\]'
    r'|!?\[[^\]]*\]\([^)]+\)|<code\b[^>]*>.*?</code>|\*\*.+?\*\*',
    caseSensitive: false,
  );
  static final _memberExpression = RegExp(
    r'^[A-O]\.[a-zA-Z_]\w*(?:[.(\[]|\s*(?:[=+*/<>]|-(?![a-zA-Z])))',
  );
  static final _repeatedMember = RegExp(r'^[A-O]\.([A-Za-z]\w*)\s+[A-O]\.\1\b');
  static final _expression = RegExp(
    r'^[（(][a-oA-O0-9]+[)）]\s*(?:[=+/^≤≥×÷]|\*(?!\*)|[<>](?![a-zA-Z])|-(?!\d))',
  );
  static final _markdownPrefix = RegExp(r'^(?:>|[-*+]\s|#{1,6}\s|\|)');

  static String _mask(String line) =>
      line.replaceAllMapped(_protected, (m) => '\uFFFC' * (m.end - m.start));
  static final _caseLabel = RegExp(
    r'^(?:'
    r'(?:材料|给定资料|资料|事件|业务|病例|案例)(?:\s*(?:[一二三四五六七八九十\d]+|[（(][一二三四五六七八九十\d]+[）)]))?'
    r'|原文|阅读材料|短文|节选|案情|基本案情|案例背景|案例材料|背景资料|背景材料|工程背景|情境材料|病例摘要|病历摘要|患者资料|临床资料'
    r')[：:]'
    r'|^(?:材料[一二三四五六七八九十\d]*|原文|阅读材料)\s',
  );
  static final _promptBreak = RegExp(
    r'^(?:'
    r'(?:问题|任务|设问)(?:\s*(?:[一二三四五六七八九十\d]+|[（(][一二三四五六七八九十\d]+[）)]))?'
    r'|(?:作答|答题|分析|设计|写作)?要求(?:[一二三四五六七八九十\d]+|[（(][一二三四五六七八九十\d]+[）)])?'
    r'|问|第[一二三四五六七八九十\d]+[问步题]'
    r'|题目描述|输入描述|输出描述|样例(?:输入|输出)?\d*|示例\d*|数据范围|约束条件'
    r')[：:]',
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
    r'^(?!(?:Note|Hint|Input|Output|Example|Answer|Question|Solution|Step|Given|Find|From|To|Time|Date)[：:])'
    r'([A-ZＡ-Ｚ]|甲|乙|丙|丁|老师|学生|旁白|[A-Z][a-z]{1,14})[：:]'
    r'(?![\\/]|\s*\w+\s*=|\s*\d+(?:[.:]\d+)?\s*$)\s*',
  );
  static RegExpMatch? _dialogue(List<String> source, int index, String line) {
    final speaker = _speaker.firstMatch(line);
    if (speaker == null) return null;
    for (final other in [index - 1, index + 1]) {
      if (other < 0 || other >= source.length) continue;
      final neighbor = _speaker.firstMatch(source[other].trim());
      if (neighbor != null && neighbor[1] != speaker[1]) return speaker;
    }
    return null;
  }

  static final _labels = [
    (QuestionBlockKind.passage, _caseLabel),
    (QuestionBlockKind.passage, _passage),
    (QuestionBlockKind.bank, _bank),
    (QuestionBlockKind.field, _promptBreak),
    (QuestionBlockKind.field, _field),
  ];
  static ({QuestionBlockKind kind, RegExpMatch match})? _label(String line) {
    for (final (kind, pattern) in _labels) {
      final m = pattern.firstMatch(line);
      if (m != null) return (kind: kind, match: m);
    }
    return null;
  }

  static final _fence = RegExp(r'^(~{3,}|`{3,}|\$\$|\\\[)');
  static final _divider = RegExp(
    r'^\|?\s*:?-{2,}:?\s*(?:\|\s*:?-{2,}:?\s*)+\|?$',
  );
  static final _rich = RegExp(
    r'\$[^$\n]+\$|\\[([]'
    r'|^\s*(?:~~~|```|\||#{1,6}\s|>\s?|[-*+]\s+|:{3,}\s*[a-z]|(?:---+|\*\*\*+|===+)\s*$)'
    r'|\n[^\n]*\|[ :|-]+\|'
    r'|</?(?:table|tr|td|th|thead|tbody|b|strong|i|em|u|del|s|mark|sup|sub|br|code|kbd|details|summary|ul|ol|li|blockquote|pre|h[1-6]|p|span|div|hr)\b[^>]*>'
    r'|\*\*(?!\s)(?:[^*\n]|\*(?!\*))+?(?<!\s)\*\*'
    r'|(?<![A-Za-z0-9_])__(?!_)(?!\s)(?!\d+__)(?:[^_\n]|_(?!_))+?(?<!\s)(?<!_)__(?!_)'
    r'|~~(?!\s)(?:[^~\n]|~(?!~))+?(?<!\s)~~'
    r'|(?<!=)==(?!\s)(?:[^=\n]|=(?!=))+?(?<!\s)==(?!=)'
    r'|`[^`\n]+`'
    r'|!?\[[^\]\n]+\]\([^)\n]+\)'
    r'|\[\^[^\]\s\n]+\]',
    multiLine: true,
    caseSensitive: false,
  );

  static bool hasMarkup(String text) => _rich.hasMatch(text);

  static int _optionValue(String marker) {
    final code = marker.codeUnitAt(marker.length == 3 ? 1 : 0);
    return code >= 0xff21 ? code - 0xfee0 : code;
  }

  static bool consecutive(String first, String second) =>
      _optionValue(second) == _optionValue(first) + 1;

  /// 同行先检查全部编号，单独一项还需与相邻行核对。
  static List<QuestionBlock> _optionLine(String line, String masked) {
    if (_memberExpression.hasMatch(line) ||
        _repeatedMember.hasMatch(line) ||
        _expression.hasMatch(line)) {
      return const [];
    }
    final matches = _choices.allMatches(masked).toList();
    if (matches.isEmpty || matches.first.start != 0) return const [];

    final result = <QuestionBlock>[];
    for (final (index, match) in matches.indexed) {
      final marker = match[1]!;
      if (index > 0 && !consecutive(result.last.marker, marker)) {
        return const [];
      }
      final end = index + 1 < matches.length
          ? matches[index + 1].start
          : line.length;
      final content = line.substring(match.end, end).trimRight();
      if (content.isEmpty) return const [];
      result.add(
        QuestionBlock(QuestionBlockKind.choice, content, marker: marker),
      );
    }
    return result;
  }

  static bool _confirmedOptions(
    List<QuestionBlock> options,
    List<String> source,
    int index, {
    String? previous,
  }) {
    if (options.isEmpty) return false;
    if (options.length > 1) return true;
    final marker = options.single.marker;
    if (previous != null && consecutive(previous, marker)) return true;
    for (var i = index + 1; i < source.length; i++) {
      final raw = source[i];
      final next = raw.trim();
      if (next.isEmpty) continue;
      if (_choices.matchAsPrefix(next) != null) {
        if (_repeatedMember.hasMatch('${source[index].trim()}\n$next')) {
          return false;
        }
        final following = _optionLine(next, _mask(next));
        return following.isNotEmpty &&
            consecutive(marker, following.first.marker);
      }
      // 只允许跳过本项的缩进续行，不跨越题号、材料或富文本块。
      if (raw == raw.trimLeft() ||
          _part.hasMatch(next) ||
          _label(next) != null ||
          _speaker.hasMatch(next) ||
          _fence.hasMatch(next) ||
          _open.hasMatch(next) ||
          _htmlBlock.hasMatch(next) ||
          _markdownPrefix.hasMatch(next)) {
        break;
      }
    }
    return false;
  }

  static final _open = RegExp(r'^(:{3,})\s*[a-zA-Z][a-zA-Z0-9_-]*');
  static final _close = RegExp(r'^:{3,}$');
  static final _htmlBlock = RegExp(r'^<(table|pre)\b', caseSensitive: false);
  static final _htmlEnd = {
    'table': RegExp(r'</table\s*>', caseSensitive: false),
    'pre': RegExp(r'</pre\s*>', caseSensitive: false),
  };

  /// 容器内的代码、公式、表格和嵌套容器都要读到自己的结束标记。
  static ({int end, bool closed})? _protectedBlock(
    List<String> source,
    int begin,
  ) {
    final stack = <int>[];
    for (var i = begin; i < source.length; i++) {
      final line = source[i].trim();
      final start = _fence.firstMatch(line)?[1];
      if (start != null) {
        final code = start.startsWith('`') || start.startsWith('~');
        final rest = line.substring(start.length);
        if (start.startsWith('`') && rest.contains('`')) {
          if (stack.isEmpty) return null;
          continue;
        }
        final end = start == r'\[' ? r'\]' : start;
        var closed = !code && rest.endsWith(end);
        while (!closed && i + 1 < source.length) {
          final next = source[++i].trim();
          closed = code
              ? next.startsWith(end) && next.replaceAll(end[0], '').isEmpty
              : next.endsWith(end);
        }
        if (stack.isEmpty || !closed) return (end: i, closed: closed);
        continue;
      }
      final html = _htmlBlock.firstMatch(line);
      if (html != null) {
        final end = _htmlEnd[html[1]!.toLowerCase()]!;
        while (!end.hasMatch(source[i]) && i + 1 < source.length) {
          i++;
        }
        if (stack.isEmpty) {
          return (end: i, closed: end.hasMatch(source[i]));
        }
        continue;
      }
      final width = _open.firstMatch(line)?[1]?.length;
      if (width != null) {
        stack.add(width);
      } else if (stack.isEmpty) {
        return null;
      } else if (_close.hasMatch(line) && line.length >= stack.last) {
        stack.removeLast();
        if (stack.isEmpty) return (end: i, closed: true);
      }
    }
    return (end: source.length - 1, closed: false);
  }

  static List<QuestionBlock> parse(String stem) {
    final source = stem.split(RegExp(r'\r\n?|\n'));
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

    void addOptions(List<QuestionBlock> options) {
      flush();
      result.addAll(options.take(options.length - 1));
      // 最后一项可能还有缩进的续行，等读到下一行再结束。
      kind = QuestionBlockKind.choice;
      marker = options.last.marker;
      lines.add(options.last.text);
    }

    void addLine(String raw, int index, {bool roman = false}) {
      final line = raw.trim();
      final part = _expression.hasMatch(line) ? null : _part.firstMatch(line);
      if (part != null && (part[1] != 'I.' || roman)) {
        flush();
        kind = QuestionBlockKind.part;
        marker = part[1]!;
        if (part[2]!.isNotEmpty) lines.add(part[2]!);
        return;
      }
      final speaker = _dialogue(source, index, line);
      final label = speaker == null
          ? _label(line)
          : (kind: QuestionBlockKind.speaker, match: speaker);
      if (label != null) {
        flush();
        kind = label.kind;
        marker = label.match[0]!.trim();
        if (label.match.end < line.length) {
          lines.add(line.substring(label.match.end));
        }
        if (kind == QuestionBlockKind.bank && lines.isNotEmpty) flush();
        return;
      }
      if (kind == QuestionBlockKind.choice) {
        if (raw != raw.trimLeft()) {
          lines.add(raw.trimLeft());
          return;
        }
        flush();
      }
      lines.add(raw);
    }

    for (var i = 0; i < source.length; i++) {
      final raw = source[i];
      final line = raw.trim();
      if (line.isEmpty) {
        if (kind == QuestionBlockKind.paragraph &&
            lines.isNotEmpty &&
            hasMarkup(lines.first)) {
          lines.add('');
        } else {
          flush();
        }
        continue;
      }
      final block = _protectedBlock(source, i);
      if (block != null) {
        final content = source.sublist(i, block.end + 1).join('\n');
        if (block.closed &&
            _open.hasMatch(line) &&
            kind == QuestionBlockKind.paragraph &&
            lines.isNotEmpty &&
            hasMarkup(lines.first)) {
          lines.add(content);
        } else {
          flush();
          result.add(
            QuestionBlock(
              block.closed ? QuestionBlockKind.rich : QuestionBlockKind.literal,
              content,
            ),
          );
        }
        i = block.end;
        continue;
      }
      if (line.contains('|') &&
          i + 1 < source.length &&
          _divider.hasMatch(source[i + 1].trim())) {
        flush();
        final begin = i;
        i++;
        while (i + 1 < source.length && source[i + 1].contains('|')) {
          final next = source[i + 1].trimLeft();
          // 表格后的题目可能也含有绝对值、逻辑或等竖线。
          if (!next.startsWith('|') &&
              (line.startsWith('|') || !_mask(next).contains('|')) &&
              (_part.hasMatch(next) ||
                  _label(next) != null ||
                  _choices.matchAsPrefix(next) != null)) {
            break;
          }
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
      final masked = _mask(line);
      final inline = _markdownPrefix.hasMatch(line)
          ? null
          : _inline.firstMatch(masked);
      if (inline != null) {
        final nested = _optionLine(
          line.substring(inline.end),
          masked.substring(inline.end),
        );
        if (_confirmedOptions(nested, source, i)) {
          flush();
          addLine(line.substring(0, inline.end).trimRight(), i);
          addOptions(nested);
          continue;
        }
      }
      // I. 既可能是第九个选项，也可能是罗马数字的第一项。
      final roman =
          (line.startsWith('I') ||
              line.startsWith('(I)') ||
              line.startsWith('（I）')) &&
          i + 1 < source.length &&
          _romanPair.hasMatch(source[i + 1].trim());
      final options = roman
          ? const <QuestionBlock>[]
          : _optionLine(line, masked);
      final previous = kind == QuestionBlockKind.choice
          ? marker
          : lines.isEmpty && result.lastOrNull?.kind == QuestionBlockKind.choice
          ? result.last.marker
          : null;
      if (_confirmedOptions(options, source, i, previous: previous)) {
        addOptions(options);
        continue;
      }
      addLine(raw, i, roman: roman);
    }
    flush();
    return result;
  }
}

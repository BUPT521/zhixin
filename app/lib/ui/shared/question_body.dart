import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import 'markdown_text.dart';

/// 只识别行首标记。保留原编号，不按序号重新编号，也不切开代码和公式。
class QuestionBody extends StatelessWidget {
  const QuestionBody({
    super.key,
    required this.title,
    required this.stem,
    this.compact = false,
  });

  final String title;
  final String stem;
  final bool compact;

  static final _marker = RegExp(
    r'^([（(]\d{1,3}[）)]|[①-⑳]|[A-H][.．、)）](?!\d)|\d{1,3}[.．、](?!\d))\s*(\S.*)$',
  );
  static final _rich = RegExp(
    r'\$|\\[([]|^\s*(?:~~~|```|\|)|\n[^\n]*\|[ :|-]+\|',
    multiLine: true,
  );
  static final _blank = RegExp(r'_{2,}');
  static final _material = RegExp(r'^(?:材料[一二三四五六七八九十\d]*|原文|阅读材料)[：:\s]');

  static List<({String marker, String text})> blocks(String stem) {
    final result = <({String marker, String text})>[];
    final lines = <String>[];
    var marker = '';
    String? fence;
    void flush() {
      final text = lines.join('\n').trimRight();
      if (text.isNotEmpty) result.add((marker: marker, text: text));
      lines.clear();
      marker = '';
    }

    for (final line in stem.split('\n')) {
      final trimmed = line.trim();
      if (fence != null) {
        lines.add(line);
        if (trimmed.endsWith(fence)) fence = null;
        continue;
      }
      final start = const [
        '```',
        '~~~',
        r'$$',
        r'\[',
      ].where(trimmed.startsWith).firstOrNull;
      if (start != null) {
        final end = start == r'\[' ? r'\]' : start;
        if (!trimmed.substring(start.length).endsWith(end)) fence = end;
        lines.add(line);
        continue;
      }
      final match = _marker.firstMatch(line);
      if (match != null) {
        flush();
        marker = match[1]!;
        lines.add(match[2]!);
      } else {
        if (_material.hasMatch(line)) flush();
        lines.add(line);
      }
    }
    flush();
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final blocks = QuestionBody.blocks(stem);
    final style = compact ? theme.text.bodyMedium : theme.text.questionStem;
    Widget content(String text) {
      if (_rich.hasMatch(text)) return MarkdownText(text, large: !compact);
      if (_blank.hasMatch(text)) {
        final pieces = <InlineSpan>[];
        var cursor = 0;
        for (final blank in _blank.allMatches(text)) {
          pieces.add(TextSpan(text: text.substring(cursor, blank.start)));
          pieces.add(
            TextSpan(
              text: blank[0],
              style: style.copyWith(color: theme.colors.primary),
            ),
          );
          cursor = blank.end;
        }
        pieces.add(TextSpan(text: text.substring(cursor)));
        return Text.rich(TextSpan(children: pieces), style: style);
      }
      return Text(text, style: style);
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty) ...[
          Text(
            title,
            style: theme.text.questionStem.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
        ],
        for (final (index, block) in blocks.indexed) ...[
          if (index > 0)
            SizedBox(height: RegExp(r'^[A-H]').hasMatch(block.marker) ? 6 : 12),
          if (block.marker.isNotEmpty)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  block.marker,
                  style: style.copyWith(
                    color: theme.colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(child: content(block.text)),
              ],
            )
          else if (_material.hasMatch(block.text))
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colors.surfaceContainerHigh,
                borderRadius: theme.radius.control,
              ),
              child: content(block.text),
            )
          else
            content(block.text),
        ],
      ],
    );
  }
}

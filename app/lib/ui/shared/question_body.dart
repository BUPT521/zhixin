import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import 'markdown_text.dart';
import 'question_blocks.dart';
import 'workspace_widgets.dart' show HairlineDivider;

/// 提案、原题与解法共用同一套内容块。分组只影响布局，始终按原文顺序朗读。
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

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final style = compact
        ? theme.text.bodyMedium
        : theme.text.questionStem.copyWith(
            fontWeight: FontWeight.w400,
            height: 1.6,
          );
    final blocks = QuestionBlocks.parse(stem);
    final children = <Widget>[
      if (title.isNotEmpty) ...[
        Text(
          title,
          style: (compact ? theme.text.rowTitle : theme.text.questionStem)
              .copyWith(fontWeight: FontWeight.w600),
        ),
        if (!compact && blocks.isNotEmpty) ...[
          SizedBox(height: theme.space.sm),
          const HairlineDivider(),
        ],
      ],
    ];
    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      final kind = block.kind;
      final tight =
          kind == QuestionBlockKind.choice ||
          kind == QuestionBlockKind.speaker &&
              i > 0 &&
              blocks[i - 1].kind == kind;
      if (children.isNotEmpty) {
        children.add(
          SizedBox(
            height: tight ? (compact ? 4 : 6) : (compact ? 8 : theme.space.md),
          ),
        );
      }
      if (kind == QuestionBlockKind.choice) {
        final start = i;
        while (i + 1 < blocks.length &&
            blocks[i + 1].kind == kind &&
            QuestionBlocks.consecutive(
              blocks[i].marker,
              blocks[i + 1].marker,
            )) {
          i++;
        }
        children.add(
          QuestionChoices(choices: blocks.sublist(start, i + 1), style: style),
        );
        continue;
      }
      final body = QuestionContent(
        block.text,
        style: style,
        rich: kind == QuestionBlockKind.rich,
      );
      children.add(switch (kind) {
        QuestionBlockKind.literal => Text(block.text, style: style),
        QuestionBlockKind.passage => QuestionPassage(
          label: block.marker,
          child: body,
        ),
        QuestionBlockKind.bank => QuestionWordBank(block: block, style: style),
        QuestionBlockKind.part ||
        QuestionBlockKind.speaker ||
        QuestionBlockKind.field => QuestionLabeledLine(
          field: kind == QuestionBlockKind.field,
          label: block.marker,
          style: style,
          child: body,
        ),
        _ => body,
      });
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// 普通文本保留换行。混有公式时只替换公式和行内代码之外的填空线。
class QuestionContent extends StatelessWidget {
  const QuestionContent(
    this.text, {
    super.key,
    required this.style,
    this.rich = false,
  });
  final String text;
  final TextStyle style;
  final bool rich;
  // 标识符内部的双下划线和跨行数字不构成填空。
  static const _line = r'(?<![A-Za-z0-9_])_{2,}(?![A-Za-z0-9_])|＿{2,}';
  static const _numbered = r'_{2,}[ \t　]*(\d{1,3})[ \t　]*_{2,}';
  static final _blank = RegExp(
    '$_numbered|$_line|'
    r'（[ \t\u3000]*）|\([ \t\u3000]{2,}\)|【[ \t\u3000]*】',
  );
  // 保留代码、链接和加粗标记，混排时让编号与对应的填空线一起显示。
  static final _mathOrBlank = RegExp(
    r'`[^`]*`|\$\$[\s\S]*?\$\$|\$[^$\n]*\$|\\\([\s\S]*?\\\)|\\\[[\s\S]*?\\\]'
    r'|!?\[[^\]\n]*\]\([^)]+\)|<code\b[^>]*>.*?</code>'
    '|$_numbered|'
    r'__[^_\s][^_\n]*?__'
    '|($_line)',
    caseSensitive: false,
  );

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty) return const SizedBox.shrink();
    if (rich || QuestionBlocks.hasMarkup(text)) {
      final math = text.contains(r'$') || text.contains(r'\(');
      final source = rich
          ? text
          : text.replaceAllMapped(_mathOrBlank, (m) {
              if (m[1] case final number?) {
                return r'$\underline{\quad ' + number + r' \quad}$';
              }
              return math && m[2] != null ? r'$\underline{\qquad}$' : m[0]!;
            });
      return MarkdownText(source, textStyle: style);
    }
    if (!_blank.hasMatch(text)) return Text(text, style: style);
    final pieces = <InlineSpan>[];
    var cursor = 0;
    for (final blank in _blank.allMatches(text)) {
      pieces.add(TextSpan(text: text.substring(cursor, blank.start)));
      pieces.add(
        TextSpan(
          text: blank[0],
          style: style.copyWith(
            color: context.zhixin.colors.primary,
            backgroundColor: context.zhixin.colors.primarySoft,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      cursor = blank.end;
    }
    pieces.add(TextSpan(text: text.substring(cursor)));
    return Text.rich(TextSpan(children: pieces), style: style);
  }
}

const _optionPadding = EdgeInsets.symmetric(horizontal: 6, vertical: 2);

TextStyle _labelStyle(TextStyle style, {required bool option}) =>
    style.copyWith(
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
      fontSize: option ? (style.fontSize ?? 14) * .88 : style.fontSize,
    );

/// 小问、说话人和题设标签采用悬挂缩进，标签较长时另起一行。
class QuestionLabeledLine extends StatelessWidget {
  const QuestionLabeledLine({
    this.option = false,
    this.field = false,
    super.key,
    required this.label,
    required this.child,
    required this.style,
  });
  final bool option;
  final bool field;
  final String label;
  final QuestionContent child;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final text = Text(
      label,
      style: _labelStyle(style, option: option).copyWith(
        color: option
            ? theme.colors.onPrimaryContainer
            : field
            ? theme.colors.onSurface
            : theme.colors.primary,
      ),
    );
    final heading = option
        ? Container(
            padding: _optionPadding,
            decoration: BoxDecoration(
              color: theme.colors.primaryContainer,
              borderRadius: theme.radius.tag,
            ),
            child: text,
          )
        : text;
    return LayoutBuilder(
      builder: (context, box) {
        final em = MediaQuery.textScalerOf(context).scale(style.fontSize ?? 16);
        if (em * label.length > box.maxWidth * .45 ||
            (field && QuestionBlocks.hasMarkup(child.text))) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [heading, child],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            heading,
            SizedBox(width: theme.space.tight),
            Expanded(child: child),
          ],
        );
      },
    );
  }
}

/// 只有足够宽且选项简短时才用双栏。公式、长句及大字体继续逐项纵排。
class QuestionChoices extends StatelessWidget {
  const QuestionChoices({
    super.key,
    required this.choices,
    required this.style,
  });
  final List<QuestionBlock> choices;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return LayoutBuilder(
      builder: (context, box) {
        final em = MediaQuery.textScalerOf(context).scale(style.fontSize ?? 16);
        final gap = theme.space.md;
        final half = (box.maxWidth - gap) / 2;
        final labelStyle = _labelStyle(style, option: true);
        double width(String value, TextStyle font) => TextPainter.computeWidth(
          text: TextSpan(text: value, style: font),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
        );

        bool fits(QuestionBlock item) {
          if (item.text.contains('\n') || QuestionBlocks.hasMarkup(item.text)) {
            return false;
          }
          final label =
              width(item.marker, labelStyle) + _optionPadding.horizontal;
          return label + theme.space.tight + width(item.text, style) <= half;
        }

        final two =
            choices.length >= 2 &&
            box.hasBoundedWidth &&
            half >= em * 8 &&
            choices.every(fits);
        return Wrap(
          spacing: gap,
          runSpacing: theme.space.tight,
          children: [
            for (final item in choices)
              SizedBox(
                width: two ? half : box.maxWidth,
                child: QuestionLabeledLine(
                  option: true,
                  label: item.marker,
                  style: style,
                  child: QuestionContent(item.text, style: style),
                ),
              ),
          ],
        );
      },
    );
  }
}

class QuestionPassage extends StatelessWidget {
  const QuestionPassage({super.key, required this.label, required this.child});
  final String label;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ClipRRect(
      borderRadius: theme.radius.block,
      child: Container(
        padding: EdgeInsets.all(theme.space.md),
        decoration: BoxDecoration(
          color: theme.colors.surfaceContainerHigh,
          border: BorderDirectional(
            start: BorderSide(
              color: theme.colors.primary.withValues(alpha: .65),
              width: 3,
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              label,
              style: theme.text.labelMedium.copyWith(
                color: theme.colors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: theme.space.xs),
            child,
          ],
        ),
      ),
    );
  }
}

/// 只按明确的分隔符拆词，保留短语中的空格，原顺序不变。
class QuestionWordBank extends StatelessWidget {
  const QuestionWordBank({super.key, required this.block, required this.style});
  final QuestionBlock block;
  final TextStyle style;
  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final items = block.text.split(RegExp(r'\s*[|｜、]\s*'));
    if (items.length < 2 ||
        items.any((e) => e.isEmpty) ||
        QuestionBlocks.hasMarkup(block.text)) {
      return QuestionLabeledLine(
        label: block.marker,
        style: style,
        child: QuestionContent(block.text, style: style),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          block.marker,
          style: theme.text.labelMedium.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        SizedBox(height: theme.space.tight),
        Wrap(
          spacing: theme.space.tight,
          runSpacing: theme.space.tight,
          children: [
            for (final item in items)
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: theme.space.sm,
                  vertical: theme.space.xs,
                ),
                decoration: BoxDecoration(
                  color: theme.colors.primarySoft,
                  borderRadius: theme.radius.tag,
                ),
                child: Text(item, style: style),
              ),
          ],
        ),
      ],
    );
  }
}

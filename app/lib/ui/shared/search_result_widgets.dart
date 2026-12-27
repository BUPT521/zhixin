import 'package:material_ui/material_ui.dart';

import '../../domain/rules/search_terms.dart';
import '../design/theme.dart';
import 'format.dart';

/// 查找结果里命中文字的高亮：主色加粗，不加底色。
///
/// 命中可能是一整句问句，也可能是切出来的几个实词；先按整句匹配，再按较长的
/// 实词匹配，同一位置只标一次。中文与英文都按不区分大小写的字面匹配。
class SearchHighlightText extends StatelessWidget {
  const SearchHighlightText(
    this.text, {
    super.key,
    required this.query,
    this.literal = false,
    this.style,
    this.maxLines,
    this.overflow = TextOverflow.ellipsis,
    this.textAlign,
  });

  final String text;
  final String query;
  final bool literal;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow overflow;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final base = style ?? theme.text.bodyLarge;
    final highlight = base.copyWith(
      color: theme.colors.primary,
      fontWeight: FontWeight.w600,
    );
    return Text.rich(
      TextSpan(style: base, children: _spans(highlight)),
      maxLines: maxLines,
      overflow: overflow,
      textAlign: textAlign,
    );
  }

  List<InlineSpan> _spans(TextStyle highlight) {
    if (text.isEmpty) return [TextSpan(text: text)];
    final terms = literal && query.trim().isNotEmpty
        ? [query.trim()]
        : _highlightTerms(query);
    if (terms.isEmpty) return [TextSpan(text: text)];
    final lower = text.toLowerCase();
    // 少数语言转小写会改变长度；这时退回原样显示，不让下标错位切开字符。
    if (lower.length != text.length) return [TextSpan(text: text)];

    final spans = <InlineSpan>[];
    var cursor = 0;
    var index = 0;
    while (index < text.length) {
      String? hit;
      for (final term in terms) {
        if (lower.startsWith(term.toLowerCase(), index) &&
            (!literal || hasLiteralBoundary(lower, index + term.length))) {
          hit = term;
          break;
        }
      }
      if (hit == null) {
        index++;
        continue;
      }
      if (index > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, index)));
      }
      spans.add(
        TextSpan(
          text: text.substring(index, index + hit.length),
          style: highlight,
        ),
      );
      index += hit.length;
      cursor = index;
    }
    if (cursor < text.length) spans.add(TextSpan(text: text.substring(cursor)));
    return spans;
  }

  static List<String> _highlightTerms(String query) {
    final whole = query.trim();
    if (whole.isEmpty) return const [];
    final terms = <String>[whole, ...searchTerms(whole)];
    final unique = <String>[];
    for (final term in terms) {
      final clean = term.trim();
      if (clean.isEmpty || unique.contains(clean)) continue;
      unique.add(clean);
    }
    // 长的词先试：整句与长词命中时，不被短词切成几段。
    unique.sort((left, right) => right.length.compareTo(left.length));
    return unique;
  }
}

/// “全部”里一组结果的标题：组名写条数（“题目 · 2”），右侧可放“查看全部”。
class SearchGroupHeading extends StatelessWidget {
  const SearchGroupHeading({
    super.key,
    required this.title,
    this.action,
    this.first = false,
  });

  final String title;
  final Widget? action;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.only(top: first ? theme.space.md : theme.space.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                style: theme.text.labelCompact.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

/// 一条查找结果的基础排版：正文标题、辅助说明在左，行尾摘要在右，不套卡片。
class SearchResultRow extends StatelessWidget {
  const SearchResultRow({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.semanticLabel,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                title,
                if (subtitle != null) ...[
                  SizedBox(height: theme.space.xs),
                  subtitle!,
                ],
              ],
            ),
          ),
          if (trailing != null) ...[SizedBox(width: theme.space.md), trailing!],
        ],
      ),
    );
    final content = Semantics(
      button: onTap != null,
      label: semanticLabel,
      child: body,
    );
    if (onTap == null) return content;
    return PressFeedback.tint(
      enabled: true,
      suppressible: true,
      color: theme.colors.pressed,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          onTap: onTap,
          child: content,
        ),
      ),
    );
  }
}

/// 查找没有命中时的一句说明，例如“事项里没有找到‘泰勒’”。
///
/// 不套卡片；说明与可选动作纵向居中排开，宽屏下也保持单行句子居中。
class SearchEmptyState extends StatelessWidget {
  const SearchEmptyState({
    super.key,
    required this.message,
    this.description,
    this.action,
  });

  final String message;
  final String? description;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: theme.space.sm,
        vertical: theme.space.xl,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.text.bodyLarge.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
          if (description != null)
            Padding(
              padding: EdgeInsets.only(top: theme.space.sm),
              child: Text(
                description!,
                textAlign: TextAlign.center,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ),
          if (action != null)
            Padding(
              padding: EdgeInsets.only(top: theme.space.md),
              child: action!,
            ),
        ],
      ),
    );
  }
}

/// 查找结果里的日期写法：今天、昨天或“12月15日”。
String searchDayText(DateTime time, {DateTime? now}) {
  // 日期按设备本地日历日比较；记录时间多为 UTC，直接取年月日会在跨零点
  // 或非 UTC 时区把“今天”写成“昨天”。
  final current = (now ?? DateTime.now()).toLocal();
  final local = time.toLocal();
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(local.year, local.month, local.day);
  final days = today.difference(day).inDays;
  if (days == 0) return '今天';
  if (days == 1) return '昨天';
  return monthDay(local);
}

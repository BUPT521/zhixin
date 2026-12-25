import 'package:forui_lucide/forui_lucide.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

/// 知新正文共用的安全 HTML 标签表。
///
/// `GptMarkdownConfig.htmlTags` 会叠加在 `MarkdownHtml.defaults` 之上，因此
/// 这里显式把 `img` 与 `svg` 置为 `null`（留在纯文本），避免原始 HTML 在正文里
/// 触发静默图片加载或 SVG 解析；`script`、`style`、`iframe` 等标签保留默认
/// 隐藏规则。`<kbd>` 渲染为键盘按键样式，`<details>` 与 `<summary>` 升级为
/// 可交互的折叠块，其余常见排版标签与 `<table>`（含 `colspan`/`rowspan`）直接
/// 复用库内 AST 与主题样式。
///
/// 该映射必须保持顶层唯一引用，以保证 `GptMarkdownConfig.isSame` 按引用比较时
/// 不破坏分段缓存。
final Map<String, HtmlTag?> zhixinHtmlTags = Map<String, HtmlTag?>.unmodifiable(
  <String, HtmlTag?>{
    'img': null,
    'svg': null,
    'kbd': const HtmlTag.inline(_buildKbdSpan, true),
    'summary': const HtmlTag.block(),
    'details': const HtmlTag.block(_buildHtmlDetailsBlock),
  },
);

/// 材料阅读页共用的安全 HTML 标签表。
///
/// 在 [zhixinHtmlTags] 的基础上保留 `MarkdownHtml.defaults` 的 `img` 规则，
/// 交由材料阅读页自己的 `imageBuilder` 处理：本机内容寻址附件直接加载，外链
/// 图片仍不发起静默请求，OCR 语法中的相对路径图片则显示为引导查看原件的占位。
/// `svg` 继续禁用，保持顶层唯一引用以免破坏分段缓存。
final Map<String, HtmlTag?> zhixinMaterialHtmlTags =
    Map<String, HtmlTag?>.unmodifiable(<String, HtmlTag?>{
      'svg': null,
      'kbd': const HtmlTag.inline(_buildKbdSpan, true),
      'summary': const HtmlTag.block(),
      'details': const HtmlTag.block(_buildHtmlDetailsBlock),
    });

final InlinePattern _superscriptPattern = InlinePattern(
  pattern: RegExp(r'(?<!\[|\^)\^(?!\s)[^\^\s\[\]\n]{1,24}\^(?!\^)'),
  builder: _buildSuperscriptSpan,
);
final InlinePattern _subscriptPattern = InlinePattern(
  pattern: RegExp(r'(?<!~)~(?!\s)[^~\s\n]{1,24}~(?!~)'),
  builder: _buildSubscriptSpan,
);
final List<InlinePattern> _highlightInnerPatterns =
    List<InlinePattern>.unmodifiable(<InlinePattern>[
      _superscriptPattern,
      _subscriptPattern,
    ]);

/// 知新正文共用的行内扩展规则。
///
/// 保持顶层唯一引用，避免每次重建重新失效分段与解析缓存。
/// - `==重点==`：高亮标记（跳过首尾空白与 `===`，支持内部强调/代码等嵌套格式）。
/// - `^上标^`：短上标（跳过空白与 `[^1]` 脚注语法）。
/// - `~下标~`：短下标（跳过空白与 `~~删除线~~`）。
///
/// 注：`^...^` 与 `~...~` 使用 `WidgetSpan` 渲染以兼容中文字体缺字形与统一缩放，
/// 代价是 `SelectionArea` 复制时不会带上占位盒中的上下标文字。
final List<InlinePattern> zhixinInlinePatterns =
    List<InlinePattern>.unmodifiable(<InlinePattern>[
      InlinePattern(
        pattern: RegExp(r'(?<!=)==(?!\s)(?:[^=\n]|=(?!=))+?(?<!\s)==(?!=)'),
        builder: _buildHighlightSpan,
      ),
      _superscriptPattern,
      _subscriptPattern,
    ]);

/// 知新正文共用的块级扩展容器规则。
///
/// 支持 `:::details`（可折叠，默认收起）以及 `note`、`tip`、`important`、
/// `warning`、`caution`、`example`、`definition`、`theorem`、`summary` 容器。
/// 保持顶层唯一引用以维持缓存命中。
final List<MarkdownBlockComponent> zhixinBlockComponents =
    List<MarkdownBlockComponent>.unmodifiable(<MarkdownBlockComponent>[
      const MarkdownBlockComponent(
        syntax: _ContainerBlockSyntax(),
        builder: _buildContainerBlock,
      ),
    ]);

const int _maxContainerDepth = 4;

class _ContainerDepth extends InheritedWidget {
  const _ContainerDepth({required this.depth, required super.child});

  final int depth;

  static int of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ContainerDepth>()?.depth ?? 0;

  @override
  bool updateShouldNotify(_ContainerDepth oldWidget) =>
      oldWidget.depth != depth;
}

final RegExp _inlineMarkupHint = RegExp(r'[*_`$^~\[<\\]');

InlineSpan _buildHighlightSpan(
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
  if (!_inlineMarkupHint.hasMatch(inner)) {
    return TextSpan(text: inner, style: highlightStyle);
  }
  final rendered = PlusparseRenderer.render(
    context,
    inner,
    GptMarkdownConfig(
      style: highlightStyle,
      html: true,
      htmlTags: zhixinHtmlTags,
      inlinePatterns: _highlightInnerPatterns,
    ),
    inlineOnly: true,
  );
  return TextSpan(children: rendered, style: highlightStyle);
}

InlineSpan _buildSuperscriptSpan(
  BuildContext context,
  RegExpMatch match,
  TextStyle style,
) {
  final raw = match.group(0) ?? '';
  if (raw.length <= 2) return TextSpan(text: raw, style: style);
  return _buildScriptSpan(
    context,
    raw.substring(1, raw.length - 1),
    style,
    raised: true,
  );
}

InlineSpan _buildSubscriptSpan(
  BuildContext context,
  RegExpMatch match,
  TextStyle style,
) {
  final raw = match.group(0) ?? '';
  if (raw.length <= 2) return TextSpan(text: raw, style: style);
  return _buildScriptSpan(
    context,
    raw.substring(1, raw.length - 1),
    style,
    raised: false,
  );
}

InlineSpan _buildScriptSpan(
  BuildContext context,
  String text,
  TextStyle style, {
  required bool raised,
}) {
  final script =
      GptMarkdownTheme.of(context).styleSheet.script ?? const ScriptStyle();
  final scale = script.scale ?? ScriptStyle.defaultScale;
  final baseSize = style.fontSize ?? 14;
  return WidgetSpan(
    alignment: raised ? PlaceholderAlignment.top : PlaceholderAlignment.bottom,
    child: Text(
      text,
      style: style.copyWith(
        fontSize: baseSize * scale,
        color: script.color ?? style.color,
      ),
    ),
  );
}

InlineSpan _buildKbdSpan(BuildContext context, HtmlElementDetails element) {
  final theme = context.zhixin;
  final baseStyle = element.style;
  final fontSize = (baseStyle.fontSize ?? 14) * 0.85;
  final label = element.source.trim();
  if (label.isEmpty) return const TextSpan(text: '');
  return WidgetSpan(
    alignment: PlaceholderAlignment.baseline,
    baseline: TextBaseline.alphabetic,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colors.surfaceContainerHigh,
        borderRadius: const BorderRadius.all(Radius.circular(5)),
        border: Border.all(color: theme.colors.outline, width: 0.75),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        child: Text(
          label,
          style: baseStyle.copyWith(
            fontSize: fontSize,
            fontWeight: FontWeight.w500,
            color: theme.colors.onSurface,
            height: 1.25,
          ),
        ),
      ),
    ),
  );
}

Widget _buildHtmlDetailsBlock(
  BuildContext context,
  HtmlElementDetails element,
) {
  final (:found, :rest) = element.take('summary');
  final theme = context.zhixin;
  final titleWidget = found == null
      ? Text(
          '展开详情',
          style: theme.text.bodyMedium.copyWith(
            fontWeight: FontWeight.w600,
            color: theme.colors.onSurface,
          ),
        )
      : DefaultTextStyle.merge(
          style: theme.text.bodyMedium.copyWith(
            fontWeight: FontWeight.w600,
            color: theme.colors.onSurface,
          ),
          child: element.buildBlocks(found.children),
        );
  final initialOpen =
      element['open'] != null ||
      (!element.closed && element.attributes.isEmpty);
  return _CollapsibleDisclosure(
    title: titleWidget,
    initialExpanded: initialOpen,
    child: element.buildBlocks(rest),
  );
}

class _ContainerMeta {
  const _ContainerMeta({required this.kind, required this.title});

  final String kind;
  final String title;
}

class _ContainerBlockSyntax extends MarkdownBlockSyntax {
  const _ContainerBlockSyntax();

  static final RegExp _opener = RegExp(
    r'^(:{3,})\s*([a-zA-Z][a-zA-Z0-9_-]*)(?:\s+(.*))?$',
  );
  static final RegExp _closer = RegExp(r'^(:{3,})\s*$');
  static final RegExp _codeFence = RegExp(r'^(`{3,}|~{3,})');

  static const Set<String> _supportedKinds = <String>{
    'details',
    'note',
    'tip',
    'important',
    'warning',
    'caution',
    'example',
    'definition',
    'theorem',
    'summary',
  };

  @override
  String get type => 'zhixin_container';

  @override
  String get prefix => ':::';

  @override
  MarkdownBlockMatch? parse(List<String> lines, int startLine) {
    final first = lines[startLine].trimLeft();
    final openMatch = _opener.firstMatch(first);
    if (openMatch == null) return null;
    final fenceLen = openMatch.group(1)!.length;
    final kind = openMatch.group(2)!.toLowerCase();
    if (!_supportedKinds.contains(kind)) return null;
    final title = (openMatch.group(3) ?? '').trim();

    // 维护容器冒号长度栈并跳过代码围栏内部，防止代码示例里的 `:::` 截断容器，
    // 也避免内层短围栏误关外层长围栏。
    final stack = <int>[fenceLen];
    ({String marker, int count})? codeFence;
    var end = startLine + 1;
    while (end < lines.length) {
      final line = lines[end].trimLeft();
      if (codeFence != null) {
        final rest = line;
        var count = 0;
        while (count < rest.length && rest[count] == codeFence.marker) {
          count += 1;
        }
        if (count >= codeFence.count && rest.substring(count).trim().isEmpty) {
          codeFence = null;
        }
        end += 1;
        continue;
      }
      final fenceMatch = _codeFence.firstMatch(line);
      if (fenceMatch != null) {
        final markerRun = fenceMatch.group(1)!;
        final info = line.substring(markerRun.length);
        if (!(markerRun[0] == '`' && info.contains('`'))) {
          codeFence = (marker: markerRun[0], count: markerRun.length);
          end += 1;
          continue;
        }
      }
      final closeMatch = _closer.firstMatch(line);
      if (closeMatch != null) {
        final closeLen = closeMatch.group(1)!.length;
        if (closeLen >= stack.last) {
          stack.removeLast();
          if (stack.isEmpty) break;
        }
      } else {
        final nestedOpen = _opener.firstMatch(line);
        if (nestedOpen != null &&
            _supportedKinds.contains(nestedOpen.group(2)!.toLowerCase())) {
          final nestedLen = nestedOpen.group(1)!.length;
          if (nestedLen <= stack.last) {
            stack.add(nestedLen);
          }
        }
      }
      end += 1;
    }

    final closed = stack.isEmpty && end < lines.length;
    final body = lines.sublist(startLine + 1, end).join('\n');
    return MarkdownBlockMatch(
      node: MdCustomBlock(
        type: type,
        body: body,
        data: _ContainerMeta(kind: kind, title: title),
        closed: closed,
      ),
      endLine: closed ? end + 1 : end,
    );
  }
}

class _ContainerVisual {
  const _ContainerVisual({
    required this.label,
    required this.icon,
    required this.accent,
    this.background,
  });

  final String label;
  final IconData icon;
  final Color accent;
  final Color? background;
}

_ContainerVisual _visualForContainer(BuildContext context, String kind) {
  final theme = context.zhixin;
  final alert = GptMarkdownTheme.of(context).styleSheet.alert;
  final light = Theme.of(context).brightness == Brightness.light;
  final tipColor =
      alert?.tip?.color ??
      (light ? const Color(0xFF1A7F37) : const Color(0xFF56C96E));
  final importantColor =
      alert?.important?.color ??
      (light ? const Color(0xFF6D28D9) : const Color(0xFFA78BFA));
  return switch (kind) {
    'details' => _ContainerVisual(
      label: '展开详情',
      icon: FLucideIcons.chevronRight,
      accent: theme.colors.primary,
    ),
    'tip' => _ContainerVisual(
      label: alert?.tip?.title ?? '提示',
      icon: FLucideIcons.lightbulb,
      accent: tipColor,
      background: alert?.tip?.backgroundColor,
    ),
    'important' => _ContainerVisual(
      label: alert?.important?.title ?? '重点',
      icon: FLucideIcons.bookmark,
      accent: importantColor,
      background: alert?.important?.backgroundColor,
    ),
    'warning' => _ContainerVisual(
      label: alert?.warning?.title ?? '注意',
      icon: FLucideIcons.triangleAlert,
      accent: alert?.warning?.color ?? theme.colors.attention,
      background:
          alert?.warning?.backgroundColor ?? theme.colors.attentionContainer,
    ),
    'caution' => _ContainerVisual(
      label: alert?.caution?.title ?? '风险',
      icon: FLucideIcons.circleAlert,
      accent: alert?.caution?.color ?? theme.colors.error,
      background: alert?.caution?.backgroundColor,
    ),
    'example' => _ContainerVisual(
      label: '例题',
      icon: FLucideIcons.bookOpen,
      accent: theme.colors.primary,
    ),
    'definition' => _ContainerVisual(
      label: '定义',
      icon: FLucideIcons.fileText,
      accent: light ? const Color(0xFF0F766E) : const Color(0xFF2DD4BF),
    ),
    'theorem' => _ContainerVisual(
      label: '定理',
      icon: FLucideIcons.sparkles,
      accent: importantColor,
    ),
    'summary' => _ContainerVisual(
      label: '小结',
      icon: FLucideIcons.listChecks,
      accent: tipColor,
    ),
    _ => _ContainerVisual(
      label: alert?.note?.title ?? '说明',
      icon: FLucideIcons.info,
      accent: alert?.note?.color ?? theme.colors.primary,
      background: alert?.note?.backgroundColor,
    ),
  };
}

Widget _buildContainerTitle(
  BuildContext context,
  String title,
  TextStyle style,
  GptMarkdownConfig config,
) {
  if (!_inlineMarkupHint.hasMatch(title) && !title.contains('==')) {
    return Text(title, style: style);
  }
  return GptMarkdown(
    title,
    style: style,
    textScaler: TextScaler.noScaling,
    textDirection: config.textDirection,
    textAlign: config.textAlign,
    useDollarSignsForLatex: true,
    html: config.html,
    htmlTags: config.htmlTags,
    inlinePatterns: config.inlinePatterns,
    inlineDirectives: config.inlineDirectives,
    imageBuilder: config.imageBuilder,
    onLinkTap: config.onLinkTap,
    inlineLinkBuilder: config.inlineLinkBuilder,
    onLatexTap: config.onLatexTap,
    inlineLatexBuilder: config.inlineLatexBuilder,
    blockLatexBuilder: config.blockLatexBuilder,
    inlineSourceTagBuilder: config.inlineSourceTagBuilder,
    onSourceTagTap: config.onSourceTagTap,
    isStreaming: false,
  );
}

Widget _buildContainerBlock(
  BuildContext context,
  MdCustomBlock node,
  GptMarkdownConfig config,
) {
  final meta = node.data is _ContainerMeta
      ? node.data as _ContainerMeta
      : const _ContainerMeta(kind: 'note', title: '');
  final visual = _visualForContainer(context, meta.kind);
  final displayTitle = meta.title.isEmpty ? visual.label : meta.title;
  final theme = context.zhixin;
  final depth = _ContainerDepth.of(context);
  final bodyWidget = depth >= _maxContainerDepth
      ? Text(node.body, style: config.style)
      : _ContainerDepth(
          depth: depth + 1,
          child: GptMarkdown(
            node.body,
            style: config.style,
            textScaler: TextScaler.noScaling,
            textDirection: config.textDirection,
            textAlign: config.textAlign,
            useDollarSignsForLatex: true,
            html: config.html,
            htmlTags: config.htmlTags,
            inlinePatterns: config.inlinePatterns,
            inlineDirectives: config.inlineDirectives,
            blockComponents: config.blockComponents,
            imageBuilder: config.imageBuilder,
            onLinkTap: config.onLinkTap,
            inlineLinkBuilder: config.inlineLinkBuilder,
            onLatexTap: config.onLatexTap,
            inlineLatexBuilder: config.inlineLatexBuilder,
            blockLatexBuilder: config.blockLatexBuilder,
            inlineSourceTagBuilder: config.inlineSourceTagBuilder,
            onSourceTagTap: config.onSourceTagTap,
            blockQuoteBuilder: config.blockQuoteBuilder,
            alertBuilder: config.alertBuilder,
            isStreaming: !node.closed,
          ),
        );

  if (meta.kind == 'details') {
    final titleStyle = theme.text.bodyMedium.copyWith(
      fontWeight: FontWeight.w600,
      color: theme.colors.onSurface,
    );
    return _CollapsibleDisclosure(
      title: _buildContainerTitle(context, displayTitle, titleStyle, config),
      initialExpanded: !node.closed,
      child: node.body.trim().isEmpty ? const SizedBox.shrink() : bodyWidget,
    );
  }

  final titleStyle = theme.text.bodyMedium.copyWith(
    fontWeight: FontWeight.w600,
    color: visual.accent,
  );
  final light = Theme.of(context).brightness == Brightness.light;
  final background =
      visual.background ?? visual.accent.withValues(alpha: light ? 0.07 : 0.13);
  final card = ClipRRect(
    borderRadius: theme.radius.block,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        border: BorderDirectional(
          start: BorderSide(color: visual.accent, width: 3.5),
        ),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 14, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(visual.icon, size: 16, color: visual.accent),
                const SizedBox(width: 6),
                Flexible(
                  child: _buildContainerTitle(
                    context,
                    displayTitle,
                    titleStyle,
                    config,
                  ),
                ),
              ],
            ),
            if (node.body.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              bodyWidget,
            ],
          ],
        ),
      ),
    ),
  );
  // Row + Expanded 让容器撑满正文宽度，与提示块、引用块左右对齐。
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(children: [Expanded(child: card)]),
  );
}

class _CollapsibleDisclosure extends StatefulWidget {
  const _CollapsibleDisclosure({
    required this.title,
    required this.child,
    this.initialExpanded = false,
  });

  final Widget title;
  final Widget child;
  final bool initialExpanded;

  @override
  State<_CollapsibleDisclosure> createState() => _CollapsibleDisclosureState();
}

class _CollapsibleDisclosureState extends State<_CollapsibleDisclosure> {
  late bool _expanded = widget.initialExpanded;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final duration = context.motionOf(theme.motion.fast);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: theme.colors.card,
          borderRadius: theme.radius.block,
          border: Border.all(color: theme.colors.outlineVariant, width: 0.75),
        ),
        child: ClipRRect(
          borderRadius: theme.radius.block,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                button: true,
                expanded: _expanded,
                child: InkWell(
                  onTap: () => setState(() => _expanded = !_expanded),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        AnimatedRotation(
                          turns: _expanded ? 0.25 : 0,
                          duration: duration,
                          curve: theme.motion.move,
                          child: Icon(
                            FLucideIcons.chevronRight,
                            size: 16,
                            color: theme.colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(child: widget.title),
                      ],
                    ),
                  ),
                ),
              ),
              AnimatedCrossFade(
                firstChild: const SizedBox.shrink(),
                secondChild: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(
                        color: theme.colors.outlineVariant,
                        width: 0.75,
                      ),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                    child: widget.child,
                  ),
                ),
                crossFadeState: _expanded
                    ? CrossFadeState.showSecond
                    : CrossFadeState.showFirst,
                duration: duration,
                sizeCurve: theme.motion.move,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

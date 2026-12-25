import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderProxyBox, RenderTable;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../ai/llm_client.dart';
import '../design/theme.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';
import 'markdown_extensions.dart';
import 'streaming_markdown.dart';
import 'streaming_reply.dart';

/// 横向提示条的粗细，同时也是它挪到表格外框下沿之外的距离。
const double _markdownScrollbarThickness = 2;

/// 只给超出正文宽度的内容显示位置提示。保持滚动条不接收手势，
/// 避免它与公式点按和文本长按选择争用触摸区域。
class _MarkdownScrollBehavior extends MaterialScrollBehavior {
  const _MarkdownScrollBehavior(this.parent);

  final ScrollBehavior parent;

  @override
  Set<PointerDeviceKind> get dragDevices => {
    ...parent.dragDevices,
    PointerDeviceKind.mouse,
  };

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      parent.getScrollPhysics(context);

  @override
  bool shouldNotify(_MarkdownScrollBehavior oldDelegate) =>
      parent != oldDelegate.parent;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (axisDirectionToAxis(details.direction) != Axis.horizontal) {
      return parent.buildScrollbar(context, child, details);
    }
    // 表格的行底色按矩形铺，外框却是圆角，横向视口又不裁内容，圆角外面会
    // 露出一个方角；见 [_TableCornerClip]。公式与代码块同样横向滚动，圆角
    // 各不相同，同一层裁剪里只有画着表格时才生效。
    final radius = GptMarkdownTheme.of(context).styleSheet.table?.borderRadius;
    final content = radius == null
        ? child
        : _TableCornerClip(radius: radius, child: child);
    // 桌面端的 Markdown 表格已提供可拖动的滚动条。
    final existing = context.findAncestorWidgetOfExactType<Scrollbar>();
    if (details.controller == null ||
        existing?.controller == details.controller) {
      return content;
    }
    // 提示条紧贴内容下沿。继承屏幕底部安全区会让它上移到正文中间。
    return RawScrollbar(
      controller: details.controller,
      padding: EdgeInsets.zero,
      thumbVisibility: true,
      interactive: false,
      thickness: _markdownScrollbarThickness,
      crossAxisMargin: -_markdownScrollbarThickness,
      radius: const Radius.circular(1),
      thumbColor: context.zhixin.colors.onSurfaceVariant.withValues(
        alpha: 0.45,
      ),
      child: content,
    );
  }
}

/// 把表格裁到它自己的圆角里。
///
/// 表格的外框画成圆角，行底色却按矩形铺：深色下表头底色比页面亮得多，方角
/// 从圆角外框边缘露出来；浅色下表头底色本来就贴近页面底色，露出来也看不见。
/// 横向视口在表格放得下时与表格同宽、放不下时正好裁在表格上，所以裁这一层
/// 等于裁表格外框。
///
/// 只有子树里画着表格时才裁：公式与代码块也走横向滚动，它们各自的圆角与表格
/// 不同，一并裁会削掉自己的角。
class _TableCornerClip extends SingleChildRenderObjectWidget {
  const _TableCornerClip({required this.radius, required super.child});

  final Radius radius;

  @override
  _RenderTableCornerClip createRenderObject(BuildContext context) =>
      _RenderTableCornerClip(radius);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTableCornerClip renderObject,
  ) {
    renderObject.radius = radius;
  }
}

class _RenderTableCornerClip extends RenderProxyBox {
  _RenderTableCornerClip(this._radius);

  Radius _radius;
  bool _paintsTable = false;

  set radius(Radius value) {
    if (_radius == value) return;
    _radius = value;
    markNeedsPaint();
  }

  @override
  void performLayout() {
    super.performLayout();
    _paintsTable = _containsTable(child);
  }

  static bool _containsTable(RenderObject? node) {
    if (node == null) return false;
    if (node is RenderTable) return true;
    var found = false;
    void visit(RenderObject element) {
      if (found) return;
      found = _containsTable(element);
    }

    node.visitChildren(visit);
    return found;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_paintsTable) {
      super.paint(context, offset);
      return;
    }
    final bounds = Offset.zero & size;
    context.pushClipRRect(
      needsCompositing,
      offset,
      bounds,
      RRect.fromRectAndRadius(bounds, _radius),
      _paintContents,
    );
  }

  void _paintContents(PaintingContext context, Offset offset) =>
      super.paint(context, offset);
}

final RegExp _topLevelTaskItem = RegExp(
  r'^[-*+] (?=\[[ xX]\] )',
  multiLine: true,
);

/// 把顶格的任务清单项 `- [ ] 事项` 改写成 `[ ] 事项`。
///
/// 渲染库把任务项当作“列表项里放一个勾选框”，前面会多出一个圆点；顶格的
/// `[ ]` 行则直接渲染为勾选框。只改顶格的行，嵌套在其他列表里的任务项保持
/// 原样；围栏代码块里的内容不动。改写只发生在行首，已经到达的前文不会因为
/// 后续分片而变化，流式追加仍然是前缀延续。
@visibleForTesting
String liftTopLevelTaskItems(String text) {
  if (!text.contains('] ') || !_topLevelTaskItem.hasMatch(text)) return text;
  final lines = text.split('\n');
  int? fenceChar;
  var fenceLength = 0;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trimLeft();
    if (fenceChar != null) {
      if (trimmed.isNotEmpty && trimmed.codeUnitAt(0) == fenceChar) {
        var run = 0;
        while (run < trimmed.length && trimmed.codeUnitAt(run) == fenceChar) {
          run++;
        }
        if (run >= fenceLength && trimmed.substring(run).trim().isEmpty) {
          fenceChar = null;
          fenceLength = 0;
        }
      }
      continue;
    }
    if (trimmed.isNotEmpty) {
      final marker = trimmed.codeUnitAt(0);
      if (marker == 0x60 || marker == 0x7E) {
        var run = 0;
        while (run < trimmed.length && trimmed.codeUnitAt(run) == marker) {
          run++;
        }
        final info = trimmed.substring(run);
        // 反引号围栏的说明文字不能带反引号，否则这一行是行内代码，不是围栏。
        if (run >= 3 && !(marker == 0x60 && info.contains('`'))) {
          fenceChar = marker;
          fenceLength = run;
          continue;
        }
      }
    }
    if (_topLevelTaskItem.matchAsPrefix(line) != null) {
      lines[i] = line.substring(2);
    }
  }
  return lines.join('\n');
}

/// 回答正文的 Markdown 渲染，流式与完成态共用同一个 [StreamingMarkdownBody]。
///
/// 生成中与完成态都套选择区（原因见 [build] 里的说明）；HTML 仅启用不含
/// `img`/`svg` 的安全排版白名单，防止标签在回答里触发静默网络请求；`$...$`
/// 按公式渲染。支持 `==高亮==`、`^上标^`、`~下标~`、`:::容器:::` 与可折叠
/// `<details>`，以及引用角标、脚注与公式点击查看/复制。
/// 流式期间在开启动态效果时采用中文按字柔和渐显与块级平滑展开；结尾收束阶段
/// 会将末尾三点指示柔和淡出，再衔接正式消息。
///
/// 生成中与完成态搭出同一套组件层级：同一位置的 [streaming] 由真变假时，
/// 正文连同已经排好的段落原地落定，收尾那一帧不再整条重新解析、构建与排版。
class MarkdownText extends StatelessWidget {
  const MarkdownText(
    this.text, {
    super.key,
    this.streaming = false,
    this.large = false,
    this.textStyle,
    this.htmlTags,
    this.imageBuilder,
    this.phase,
    this.settling = false,
    this.fadeBudget,
    this.progressive = false,
  });

  /// 见 [StreamingMarkdownBody.progressive]；只对完成态生效。
  final bool progressive;

  final String text;
  final bool streaming;

  /// 完整回答用大一号的正文，长讲解在手机上不会太密；短摘要仍用正文尺寸。
  final bool large;

  /// 自定义正文字号与样式；为空时按 [large] 取主题里的正文档位。
  final TextStyle? textStyle;

  /// 自定义 HTML 标签表；为空时使用禁止 `img` 与 `svg` 的 [zhixinHtmlTags]。
  final Map<String, HtmlTag?>? htmlTags;

  /// 自定义图片构建器；为空时继续使用不发起静默网络请求的占位。
  final ImageBuilder? imageBuilder;

  /// 生成中的回答阶段；当正文已出现但模型临时转入查阅资料时给出温和提示。
  final AnswerPhase? phase;

  /// 流式正文已收完，正在等待末段字符淡入落定；此时将末尾三点柔和淡出。
  final bool settling;
  final FadeBudget? fadeBudget;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final resolvedTextStyle =
        textStyle ?? (large ? theme.text.bodyLarge : theme.text.bodyMedium);
    final resolvedHtmlTags = htmlTags ?? zhixinHtmlTags;
    final resolvedImageBuilder = imageBuilder ?? _blockedImage;
    // 选择区在生成中也套上：Flutter 的 Text 在有没有选择区时会搭出不同的
    // 结构，收尾时才套会让每一段都换掉渲染对象、重新排版。正文按段缓存，
    // 每个分片只有尾段的选区片段重新注册，前面的段不受影响。
    final markdown = SelectionArea(
      child: StreamingMarkdownBody(
        fadeBudget: streaming && settling ? fadeBudget : null,
        text: liftTopLevelTaskItems(text),
        useDollarSignsForLatex: true,
        streaming: streaming,
        animate: !context.reduceMotion,
        progressive: progressive,
        onFootnoteTap: (number, body) =>
            _showFootnoteSheet(context, number, body),
        config: GptMarkdownConfig(
          style: resolvedTextStyle,
          html: true,
          htmlTags: resolvedHtmlTags,
          inlinePatterns: zhixinInlinePatterns,
          blockComponents: zhixinBlockComponents,
          inlineLatexBuilder: _inlineFormula,
          blockLatexBuilder: _blockFormula,
          onLatexTap: (details) => _showLatexSheet(context, details),
          inlineSourceTagBuilder: (details) => _sourceTag(context, details),
          blockQuoteBuilder: _blockQuote,
          alertBuilder: _alert,
          checkboxBuilder: _taskCheckbox,
          imageBuilder: resolvedImageBuilder,
          onLinkTap: (url, _) => _openLink(context, url),
        ),
      ),
    );
    final showReading = streaming && !settling && phase == AnswerPhase.reading;
    // 完成态同样放在这一列里，只是不带末尾的三点提示，层级与生成中一致。
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 只扩展正文内部的横向拖动，外层对话列表仍使用平台默认手势。
        ScrollConfiguration(
          behavior: _MarkdownScrollBehavior(ScrollConfiguration.of(context)),
          child: markdown,
        ),
        if (streaming)
          Padding(
            padding: EdgeInsets.only(top: theme.space.sm),
            child: _StreamingFooter(
              visible: !settling,
              statusLabel: showReading ? answerPhaseLabel(phase!) : null,
            ),
          ),
      ],
    );
    // 对话列表给正文无限高度，由列表统一滚动。独立放进限高窗口时，
    // 正文和生成提示共用一个滚动区，避免提示占满剩余高度。
    return LayoutBuilder(
      builder: (context, constraints) => constraints.hasBoundedHeight
          ? SingleChildScrollView(primary: false, child: content)
          : content,
    );
  }

  static InlineSpan _inlineFormula(InlineLatexBuildDetails details) =>
      details.asWidgetSpan(
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: details.onTap,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: details.defaultWidget(),
          ),
        ),
      );

  /// 块级公式居中，点按区域只在公式本身上，两侧空白不弹公式面板。
  static Widget _blockFormula(BlockLatexBuildDetails details) => Align(
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: details.onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
        child: details.defaultWidget(),
      ),
    ),
  );

  /// 任务清单的勾选框：按正文字号画一个小方框，不用 Material 复选框的
  /// 48 像素触摸区，清单行距与普通段落一致。勾选状态来自原文，只作展示。
  static Widget _taskCheckbox(
    BuildContext context,
    bool checked,
    Widget content,
    CheckboxStyle style,
  ) {
    final theme = context.zhixin;
    final size = style.size ?? 16;
    final radius = BorderRadius.all(style.borderRadius ?? Radius.circular(4));
    final box = Semantics(
      checked: checked,
      label: checked ? '已完成' : '未完成',
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: checked ? style.checkedColor ?? theme.colors.primary : null,
            borderRadius: radius,
            border: checked
                ? null
                : Border.all(
                    color: style.uncheckedColor ?? theme.colors.outline,
                    width: 1.5,
                  ),
          ),
          child: checked
              ? Icon(
                  FLucideIcons.check,
                  size: size * 0.78,
                  color: style.checkColor ?? theme.colors.onPrimary,
                )
              : null,
        ),
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text.rich(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: 2,
                end: style.gapAfterBox ?? 8,
              ),
              child: box,
            ),
          ),
        ),
        Flexible(child: content),
      ],
    );
  }

  /// 引用块裁切到圆角内，避免左侧竖条两端伸出底色圆角之外；同时显式提供
  /// [_alert]，避免定制引用块时连带关闭 `[!NOTE]` 等提示块渲染。
  static Widget _blockQuote(
    BuildContext context,
    Widget content,
    BlockQuoteStyle style,
  ) {
    final radius = style.barRadius;
    final barColor =
        style.barColor ?? Theme.of(context).colorScheme.onSurfaceVariant;
    final barWidth = style.barWidth ?? 3;
    final background = style.backgroundColor;
    Widget child = content;
    if (style.padding case final padding?) {
      child = Padding(padding: padding, child: child);
    }
    // 竖条与底色放在内层矩形上，再由外层统一裁成圆角，避免非均匀边框与
    // BoxDecoration.borderRadius 同用时触发断言。
    child = DecoratedBox(
      decoration: BoxDecoration(
        color: background != null && background.a > 0 ? background : null,
        border: BorderDirectional(
          start: BorderSide(color: barColor, width: barWidth),
        ),
      ),
      child: child,
    );
    if (radius != null && radius != Radius.zero) {
      child = ClipRRect(borderRadius: BorderRadius.all(radius), child: child);
    }
    // 撑满正文宽度，与提示块、容器块对齐，不随引文长短忽宽忽窄。
    child = Row(children: [Expanded(child: child)]);
    if (style.margin case final margin?) {
      child = Padding(padding: margin, child: child);
    }
    return child;
  }

  static Widget _alert(BuildContext context, AlertBuildDetails details) =>
      details.defaultAlert();

  InlineSpan _sourceTag(BuildContext context, SourceTagBuildDetails details) {
    final theme = context.zhixin;
    final url = details.url;
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Semantics(
          label: '引用 ${details.id}',
          button: true,
          excludeSemantics: true,
          child: GestureDetector(
            onTap: () => _showSourceTagSheet(context, details.id, url),
            child: PressFeedback.dim(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: theme.colors.primaryContainer,
                  borderRadius: theme.radius.block,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  child: Text(
                    details.id,
                    style: theme.text.labelSmall.copyWith(
                      color: theme.colors.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      height: 1.2,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _copyFromSheet(
    BuildContext context,
    BuildContext sheet,
    String text,
    String success,
  ) async {
    final route = ModalRoute.of(sheet);
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {
      if (sheet.mounted && route?.isCurrent == true) {
        _notice(sheet, '复制失败，请重试');
      }
      return;
    }
    // 系统写入期间用户可能已经关闭面板，不能再退出上一个页面。
    if (!sheet.mounted || route?.isCurrent != true) return;
    Navigator.of(sheet).pop();
    if (context.mounted) _notice(context, success);
  }

  Future<void> _showSourceTagSheet(
    BuildContext context,
    String id,
    String? url,
  ) async {
    if (url == null || url.trim().isEmpty) {
      _notice(context, '引用 [$id] 未附带链接');
      return;
    }
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    final openable =
        uri != null &&
        (uri.scheme == 'https' ||
            uri.scheme == 'http' ||
            uri.scheme == 'mailto');
    await showZhixinSheet<void>(
      context: context,
      title: '引用 [$id]',
      builder: (sheetContext) {
        final theme = sheetContext.zhixin;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            theme.space.page,
            theme.space.sm,
            theme.space.page,
            theme.space.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SelectableText(
                trimmed,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
              SizedBox(height: theme.space.md),
              Row(
                children: [
                  Expanded(
                    child: forui.FButton(
                      variant: forui.FButtonVariant.secondary,
                      onPress: () => _copyFromSheet(
                        context,
                        sheetContext,
                        trimmed,
                        '已复制链接',
                      ),
                      child: const Text('复制链接'),
                    ),
                  ),
                  if (openable) ...[
                    SizedBox(width: theme.space.sm),
                    Expanded(
                      child: forui.FButton(
                        onPress: () async {
                          Navigator.of(sheetContext).pop();
                          await _openLink(context, trimmed);
                        },
                        child: const Text('打开链接'),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showFootnoteSheet(
    BuildContext context,
    int number,
    String body,
  ) async {
    final text = body.trim();
    if (text.isEmpty) {
      _notice(context, '未找到脚注 [$number] 的内容');
      return;
    }
    await showZhixinSheet<void>(
      context: context,
      title: '脚注 [$number]',
      builder: (sheetContext) {
        final theme = sheetContext.zhixin;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            theme.space.page,
            theme.space.sm,
            theme.space.page,
            theme.space.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SelectionArea(
                child: GptMarkdown(
                  text,
                  style: theme.text.bodyMedium,
                  useDollarSignsForLatex: true,
                  html: true,
                  htmlTags: htmlTags ?? zhixinHtmlTags,
                  inlinePatterns: zhixinInlinePatterns,
                  blockComponents: zhixinBlockComponents,
                  inlineLatexBuilder: _inlineFormula,
                  blockLatexBuilder: _blockFormula,
                  onLatexTap: (details) => _showLatexSheet(context, details),
                  inlineSourceTagBuilder: (details) =>
                      _sourceTag(context, details),
                  blockQuoteBuilder: _blockQuote,
                  alertBuilder: _alert,
                  checkboxBuilder: _taskCheckbox,
                  imageBuilder: imageBuilder ?? _blockedImage,
                  onLinkTap: (url, _) => _openLink(context, url),
                ),
              ),
              SizedBox(height: theme.space.md),
              forui.FButton(
                variant: forui.FButtonVariant.secondary,
                onPress: () =>
                    _copyFromSheet(context, sheetContext, text, '已复制脚注内容'),
                child: const Text('复制内容'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showLatexSheet(
    BuildContext context,
    LatexTapDetails details,
  ) async {
    final source = details.source.trim();
    if (source.isEmpty) return;
    final tapped = details.tappedTex?.trim();
    final hasPart = tapped != null && tapped.isNotEmpty && tapped != source;
    final href = details.href?.trim();
    final uri = href == null ? null : Uri.tryParse(href);
    final openableHref =
        uri != null &&
        (uri.scheme == 'https' ||
            uri.scheme == 'http' ||
            uri.scheme == 'mailto');
    await showZhixinSheet<void>(
      context: context,
      title: details.inline ? '行内公式' : '块级公式',
      builder: (sheetContext) {
        final theme = sheetContext.zhixin;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            theme.space.page,
            theme.space.sm,
            theme.space.page,
            theme.space.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: theme.colors.card,
                  borderRadius: theme.radius.block,
                  border: Border.all(
                    color: theme.colors.outlineVariant,
                    width: 0.75,
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.all(theme.space.md),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: GptMarkdown(
                      '\\[\n$source\n\\]',
                      style: theme.text.bodyLarge,
                      html: false,
                    ),
                  ),
                ),
              ),
              SizedBox(height: theme.space.sm),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: theme.colors.surfaceContainerHigh,
                  borderRadius: theme.radius.inline,
                ),
                child: Padding(
                  padding: EdgeInsets.all(theme.space.sm),
                  child: SelectableText(
                    source,
                    style: theme.text.bodySmall.copyWith(
                      fontFamily: 'monospace',
                      color: theme.colors.onSurface,
                    ),
                  ),
                ),
              ),
              SizedBox(height: theme.space.md),
              Row(
                children: [
                  Expanded(
                    child: forui.FButton(
                      onPress: () => _copyFromSheet(
                        context,
                        sheetContext,
                        source,
                        '已复制 LaTeX',
                      ),
                      child: const Text('复制 LaTeX'),
                    ),
                  ),
                  if (hasPart) ...[
                    SizedBox(width: theme.space.sm),
                    Expanded(
                      child: forui.FButton(
                        variant: forui.FButtonVariant.secondary,
                        onPress: () => _copyFromSheet(
                          context,
                          sheetContext,
                          tapped,
                          '已复制选中部分',
                        ),
                        child: const Text('复制部分'),
                      ),
                    ),
                  ],
                ],
              ),
              if (openableHref) ...[
                SizedBox(height: theme.space.sm),
                forui.FButton(
                  variant: forui.FButtonVariant.secondary,
                  onPress: () async {
                    Navigator.of(sheetContext).pop();
                    await _openLink(context, href!);
                  },
                  child: const Text('打开公式链接'),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _blockedImage(
    BuildContext context,
    String url,
    double? width,
    double? height,
  ) {
    final uri = Uri.tryParse(url);
    final openable =
        uri != null && (uri.scheme == 'https' || uri.scheme == 'http');
    final theme = context.zhixin;
    return Semantics(
      label: openable ? '外链图片未加载，点击打开' : '图片未加载',
      button: openable,
      child: GestureDetector(
        onTap: openable ? () => _openLink(context, url) : null,
        child: PressFeedback.dim(
          enabled: openable,
          child: Text(
            openable ? '[外链图片：点击打开]' : '[图片未加载]',
            style: theme.text.bodySmall.copyWith(
              color: openable
                  ? theme.colors.primary
                  : theme.colors.onSurfaceVariant,
              decoration: openable ? TextDecoration.underline : null,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openLink(BuildContext context, String url) async {
    final uri = Uri.tryParse(url);
    final supported =
        uri != null &&
        (uri.scheme == 'https' ||
            uri.scheme == 'http' ||
            uri.scheme == 'mailto');
    if (!supported) {
      _notice(context, '这个链接的格式不支持打开');
      return;
    }
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && context.mounted) {
        _notice(context, '没有可以打开这个链接的应用');
      }
    } catch (_) {
      if (context.mounted) _notice(context, '没有可以打开这个链接的应用');
    }
  }

  void _notice(BuildContext context, String message) {
    if (!context.mounted) return;
    showToast(context, message);
  }
}

/// 生成首字前的统一等待提示：三点呼吸动效配合平滑切换的阶段文字。
class StreamingWaitingIndicator extends StatelessWidget {
  const StreamingWaitingIndicator({super.key, this.label = '正在回答'});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Row(
      children: [
        const StreamingHint(),
        SizedBox(width: theme.space.sm),
        Expanded(
          child: AnimatedLabel(
            label,
            alignment: Alignment.centerLeft,
            textAlign: TextAlign.start,
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class _StreamingFooter extends StatefulWidget {
  const _StreamingFooter({required this.visible, this.statusLabel});

  final bool visible;
  final String? statusLabel;

  @override
  State<_StreamingFooter> createState() => _StreamingFooterState();
}

class _StreamingFooterState extends State<_StreamingFooter>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    value: widget.visible ? 1.0 : 0.0,
  );
  late final CurvedAnimation _opacity = CurvedAnimation(
    parent: _fade,
    curve: const ZhixinMotion().exit,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.reduceMotion) {
      _fade.value = widget.visible ? 1.0 : 0.0;
    }
  }

  @override
  void didUpdateWidget(covariant _StreamingFooter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible == widget.visible) return;
    final duration = context.motionOf(context.zhixin.motion.fast);
    if (duration == Duration.zero) {
      _fade.value = widget.visible ? 1.0 : 0.0;
      return;
    }
    _fade.duration = duration;
    if (widget.visible) {
      _fade.forward();
    } else {
      _fade.reverse();
    }
  }

  @override
  void dispose() {
    _opacity.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final status = widget.statusLabel;
    // 三点画笔已直接监听透明度，淡出不需要逐帧重建整行。
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        StreamingHint(opacity: _opacity),
        if (status != null) ...[
          SizedBox(width: theme.space.sm),
          Flexible(
            child: AnimatedLabel(
              status,
              alignment: Alignment.centerLeft,
              textAlign: TextAlign.start,
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 生成中的三点提示：放在正文末尾，长回答在中段也能看出还在生成。
///
/// 三点用 [CustomPainter] 画，透明度与微幅半径呼吸写进绘制通道，每帧只重画
/// 这一小块，不重建组件，也不带着所在的回答气泡一起重画。
class StreamingHint extends StatefulWidget {
  const StreamingHint({super.key, this.opacity});

  /// 外层传入的渐显/淡出进度；为空时按完全不透明绘制。
  final Animation<double>? opacity;

  @override
  State<StreamingHint> createState() => _StreamingHintState();
}

class _StreamingHintState extends State<StreamingHint>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: context.zhixin.motion.streaming,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.reduceMotion) {
      _controller.stop();
      _controller.value = 0;
      return;
    }
    _controller.duration = context.zhixin.motion.streaming;
    if (!_controller.isAnimating) _controller.repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = context.zhixin.colors.onSurfaceVariant;
    final reduced = context.reduceMotion;
    return Semantics(
      label: '正在生成回答',
      child: RepaintBoundary(
        child: CustomPaint(
          size: const Size(_dotSize * 3 + _dotGap * 2, _dotSize),
          painter: _StreamingDotsPainter(
            progress: _controller,
            color: color,
            reduced: reduced,
            opacity: widget.opacity,
          ),
        ),
      ),
    );
  }
}

/// 每个点的直径与点之间的间隔；与原来三个 5 像素圆点、间隔 3.5 像素协调。
const double _dotSize = 5;
const double _dotGap = 3.5;

/// 三点提示的画笔：亮度与尺寸按相位温和错开，每帧只重画这一小块。
class _StreamingDotsPainter extends CustomPainter {
  _StreamingDotsPainter({
    required this.progress,
    required this.color,
    required this.reduced,
    this.opacity,
  }) : super(
         repaint: opacity == null
             ? progress
             : Listenable.merge([progress, opacity]),
       );

  final Animation<double> progress;
  final Color color;
  final bool reduced;
  final Animation<double>? opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final fade = (opacity?.value ?? 1.0).clamp(0.0, 1.0);
    if (fade <= 0.0) return;
    final paint = Paint()..style = PaintingStyle.fill;
    for (var index = 0; index < 3; index++) {
      final double radius;
      if (reduced) {
        // 减少动态效果时静止绘制三颗均匀可见的圆点，避免停在某个相位导致单点过淡。
        paint.color = color.withValues(alpha: 0.6 * fade);
        radius = _dotSize / 2;
      } else {
        // 余弦钟形波平方让波峰更集中、波谷更柔和，配合微幅半径起伏呈现呼吸节奏。
        final phase = (progress.value - index / 3) % 1;
        final wave = (1 - math.cos(phase * 2 * math.pi)) / 2;
        final crest = wave * wave;
        paint.color = color.withValues(alpha: (0.24 + 0.76 * crest) * fade);
        radius = (_dotSize / 2) * (0.86 + 0.14 * crest);
      }
      canvas.drawCircle(
        Offset(index * (_dotSize + _dotGap) + _dotSize / 2, size.height / 2),
        radius,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_StreamingDotsPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.reduced != reduced ||
      oldDelegate.opacity != opacity;
}

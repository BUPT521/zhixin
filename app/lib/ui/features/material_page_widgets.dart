import 'dart:io';
import 'dart:math' as math;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_scope.dart';
import '../../domain/rules/pdf_page_state.dart';
import '../design/theme.dart';
import '../design/zhixin_composer.dart';
import '../design/zhixin_glass.dart';
import '../design/zhixin_toast.dart';
import '../shared/image_preview.dart' show CachedImageFile, showImagePreview;
import '../shared/markdown_extensions.dart';
import '../shared/markdown_text.dart';
import '../shared/voice_question.dart';
import '../shared/workspace_widgets.dart';
import 'selected_sources.dart';

/// 阅读页页首：细体等宽的大号页码“41 / 120 页”，右侧是引用的核对状态。
///
/// 原文已核对用主色浅底勾与文字，待核实用提醒色底纹叹号与文字；没有核对
/// 结论（不是从引用进来）时不占位置。
class MaterialPageHeading extends StatelessWidget {
  const MaterialPageHeading({
    super.key,
    required this.pageNo,
    required this.totalPages,
    this.citationVerified,
    this.trailing,
    this.caption,
    this.unit = '页',
  });

  final int pageNo;
  final int totalPages;
  final bool? citationVerified;

  /// 未带引用核对状态时放在页码右侧的辅助标签（例如 PDF 的文字状态）。
  final Widget? trailing;

  /// 如“引用原文”“搜索命中的原文”或本次学习步骤的标题；为空时不写。
  final String? caption;

  /// 页码单位：普通材料是“页”，Word 材料按导入片段称“个片段”。
  final String unit;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final caption = this.caption?.trim();
    final verified = citationVerified;
    final numberStyle = theme.text.displayFigure.copyWith(
      color: colors.onSurface,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (caption != null && caption.isNotEmpty) ...[
          Text(
            caption,
            style: theme.text.bodySmall.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          SizedBox(height: theme.space.sm),
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Semantics(
                header: true,
                label: '第 $pageNo $unit，共 $totalPages $unit',
                excludeSemantics: true,
                child: Text.rich(
                  key: const ValueKey('material-page-number'),
                  TextSpan(
                    children: [
                      TextSpan(text: '$pageNo', style: numberStyle),
                      TextSpan(
                        text: ' / $totalPages $unit',
                        style: theme.text.bodyMedium.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (verified != null) ...[
              SizedBox(width: theme.space.sm),
              StatusTag(
                verified ? '原文已核对' : '待核实',
                key: const ValueKey('material-citation-status'),
                tone: verified ? TagTone.accent : TagTone.attention,
                icon: verified ? FLucideIcons.check : FLucideIcons.circleAlert,
                animated: false,
              ),
            ] else if (trailing != null) ...[
              SizedBox(width: theme.space.sm),
              trailing!,
            ],
          ],
        ),
      ],
    );
  }
}

/// 页码滑条：拖到哪一页就显示哪一页，松手才落一次阅读进度。
///
/// 滑条只负责展示与转发页码；当前页码、写 `last_read_page` 与滚动归位仍由
/// 材料页处理。只有一页时省去滑条，仍显示当前页与提问入口。
class MaterialPageScrubber extends StatelessWidget {
  const MaterialPageScrubber({
    super.key,
    required this.totalPages,
    required this.currentPageNo,
    this.citationVerified,
    required this.onPreviewPage,
    required this.onCommitPage,
    required this.onAsk,
    this.hasDraft = false,
    this.unit = '页',
  });

  /// 这份材料的总页数（Word 材料是片段数）；滑条按页码 1..总页数 推进。
  final int totalPages;
  final int currentPageNo;
  final bool? citationVerified;

  /// 拖动过程中即时显示的页。
  final ValueChanged<int> onPreviewPage;

  /// 松手后确认这一页：写阅读进度并把正文滚回页首。
  final ValueChanged<int> onCommitPage;

  /// 输入条已经展开时只保留翻页控件。
  final VoidCallback? onAsk;
  final bool hasDraft;

  /// 与页首一致：普通材料是“页”，Word 材料是“个片段”。
  final String unit;

  /// 玻璃条宽到这个尺寸时排成一行（页码、滑条与提问）。
  static const double rowWidth = 520;

  /// 排成一行时玻璃条连同离底边的距离一共占多高，供首次测量前估算。
  static const double rowReserve = 72;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final total = totalPages < 1 ? 1 : totalPages;
    final current = currentPageNo.clamp(1, total);
    final double position = total <= 1 ? 0.0 : (current - 1) / (total - 1);
    int pageAt(double value) {
      if (total <= 1) {
        return 1;
      }
      return 1 + (value * (total - 1)).round().clamp(0, total - 1);
    }

    final compact = onAsk == null;
    final slider = SliderTheme(
      data: SliderThemeData(
        trackHeight: 4,
        activeTrackColor: colors.primary,
        // 滑条压在玻璃上，主色浅底与玻璃分不开；未走过的一段取控件轮廓色。
        inactiveTrackColor: colors.outline,
        overlayColor: colors.primary.withValues(alpha: 0.12),
        overlayShape: RoundSliderOverlayShape(overlayRadius: compact ? 14 : 18),
        thumbShape: _ScrubThumbShape(
          fill: colors.surface,
          ring: colors.primary,
        ),
        trackShape: const RoundedRectSliderTrackShape(),
        activeTickMarkColor: Colors.transparent,
        inactiveTickMarkColor: Colors.transparent,
        showValueIndicator: ShowValueIndicator.never,
        disabledActiveTrackColor: colors.primary.withValues(alpha: 0.45),
        disabledInactiveTrackColor: colors.outline,
      ),
      child: Slider(
        key: const ValueKey('material-page-slider'),
        value: position,
        // 读屏和键盘每次只翻一页，避免按百分比调整后停在原页或跳过多页。
        divisions: total > 1 ? total - 1 : null,
        onChanged: total <= 1 ? null : (value) => onPreviewPage(pageAt(value)),
        onChangeEnd: total <= 1 ? null : (value) => onCommitPage(pageAt(value)),
        semanticFormatterCallback: (value) => '第 ${pageAt(value)} $unit',
      ),
    );
    final pageLabel = Text.rich(
      key: const ValueKey('material-page-label'),
      TextSpan(
        children: [
          TextSpan(
            text: '第 ',
            style: theme.text.caption.copyWith(color: colors.onSurfaceVariant),
          ),
          TextSpan(
            text: '$current',
            style: theme.text.figureSmall.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          TextSpan(
            text: ' $unit',
            style: theme.text.caption.copyWith(color: colors.onSurfaceVariant),
          ),
        ],
      ),
    );
    final ask = forui.FButton(
      key: const ValueKey('material-ask-button'),
      variant: forui.FButtonVariant.primary,
      size: forui.FButtonSizeVariant.sm,
      mainAxisSize: MainAxisSize.min,
      onPress: onAsk,
      child: Text(hasDraft ? '继续提问' : '就这一页提问'),
    );
    // Slider 需要一个 Material 祖先；材料页正文直接铺在 FScaffold 上，没有
    // Material，这里给滑条这一层补一个透明 Material，不改变玻璃表面。
    return Material(
      type: MaterialType.transparency,
      child: ZhixinLiquidGlass(
        borderRadius: theme.radius.feature,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // 输入条展开时只需页码和滑条，窄屏也能排成一行。
            if (compact) {
              return Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: theme.space.lg,
                  vertical: theme.space.xs,
                ),
                child: Row(
                  children: [
                    pageLabel,
                    if (total > 1)
                      Expanded(child: SizedBox(height: 40, child: slider))
                    else
                      const Spacer(),
                  ],
                ),
              );
            }
            if (constraints.maxWidth >= MaterialPageScrubber.rowWidth) {
              return Padding(
                padding: EdgeInsets.fromLTRB(
                  theme.space.lg,
                  theme.space.tight,
                  theme.space.sm,
                  theme.space.tight,
                ),
                child: Row(
                  children: [
                    pageLabel,
                    if (total > 1) Expanded(child: slider) else const Spacer(),
                    ask,
                  ],
                ),
              );
            }
            return Padding(
              padding: EdgeInsets.fromLTRB(
                theme.space.md,
                total > 1 ? theme.space.xs : theme.space.sm,
                theme.space.md,
                theme.space.sm,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (total > 1) SizedBox(height: 40, child: slider),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: theme.space.sm,
                    runSpacing: theme.space.xs,
                    children: [pageLabel, ask],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 收起只隐藏输入框，不影响材料、当前页或草稿。
class MaterialAskComposer extends StatelessWidget {
  const MaterialAskComposer({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.source,
    required this.onSend,
    required this.onCollapse,
    this.selections,
    this.onClearSelections,
    this.sourceReview,
  });

  final TextEditingController controller;
  final FocusNode focusNode;

  /// 如“关于《高等数学讲义》第 41 页”；翻页后随当前页更新。
  final ({String title, int pageNo}) source;

  final VoidCallback onSend;
  final VoidCallback onCollapse;
  final String? selections;
  final VoidCallback? onClearSelections;
  final Widget? sourceReview;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final review = selections != null || sourceReview != null;
    return Padding(
      key: const ValueKey('material-ask-panel'),
      padding: EdgeInsets.fromLTRB(
        QuestionComposer.horizontalInset,
        theme.space.xs,
        QuestionComposer.horizontalInset,
        theme.space.sm,
      ),
      child: QuestionComposer(
        contextItems: [
          Row(
            children: [
              Expanded(
                flex: 5,
                child: selections == null
                    ? ComposerPageLabel(
                        key: const ValueKey('material-ask-context'),
                        source: source,
                      )
                    : DraftSelectionLabel(
                        text: selections!,
                        onOpen: onSend,
                        onClear: onClearSelections,
                        clearTooltip: '移除草稿附件和标签，恢复当前页，保留文字和查找来源',
                      ),
              ),
              if (sourceReview case final label?)
                Flexible(flex: 4, child: label),
              TextButton(
                onPressed: onCollapse,
                style: TextButton.styleFrom(
                  padding: EdgeInsets.symmetric(horizontal: theme.space.sm),
                  minimumSize: const Size(44, 44),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: theme.colors.onSurfaceVariant,
                  textStyle: theme.text.labelMedium,
                ),
                child: const Text('收起'),
              ),
            ],
          ),
        ],
        input: ComposerBar(
          voiceInput: VoiceQuestionButton(
            controller: controller,
            onSend: onSend,
            review: review,
            contextLabel: review
                ? '已有待发内容，转写后请核对再发送。'
                : '关于《${source.title}》第 ${source.pageNo} 页',
          ),
          controller: controller,
          focusNode: focusNode,
          maxLines: 4,
          requireText: selections == null,
          sendIcon: review ? FLucideIcons.arrowRight : FLucideIcons.arrowUp,
          sendTooltip: review ? '查看并继续编辑' : '发送',
          textInputAction: review ? TextInputAction.go : TextInputAction.send,
          onSubmit: (value) {
            if (value.trim().isNotEmpty || selections != null) onSend();
          },
          onSend: onSend,
        ),
      ),
    );
  }
}

/// 滑条圆点：页面底色实心圆加主色描边，与原型页脚滑条一致。
class _ScrubThumbShape extends SliderComponentShape {
  const _ScrubThumbShape({required this.fill, required this.ring});

  final Color fill;
  final Color ring;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => const Size(18, 18);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;
    final radius = math.min(
      9.0,
      math.min(sizeWithOverflow.width, sizeWithOverflow.height),
    );
    canvas.drawCircle(center, radius, Paint()..color = fill);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = ring
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }
}

/// PDF 阅读视图模式：在原件页面与已提取/解析的正文之间切换。
enum PdfReadMode { original, text }

/// PDF 原件与正文的紧凑切换栏。
class PdfModeBar extends StatelessWidget {
  const PdfModeBar({super.key, required this.mode, required this.onChanged});

  final PdfReadMode mode;
  final ValueChanged<PdfReadMode> onChanged;

  static const double _trackPadding = 3;
  static const double _minHeight = 36;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Semantics(
      container: true,
      child: DecoratedBox(
        key: const ValueKey('material-pdf-mode-switcher'),
        decoration: ShapeDecoration(
          color: colors.surfaceContainerHigh,
          shape: const RoundedSuperellipseBorder(borderRadius: kCapsuleRadius),
        ),
        child: Padding(
          padding: const EdgeInsets.all(_trackPadding),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _item(
                context,
                theme,
                value: PdfReadMode.original,
                label: '原件',
                icon: FLucideIcons.fileText,
              ),
              _item(
                context,
                theme,
                value: PdfReadMode.text,
                label: '正文',
                icon: FLucideIcons.alignLeft,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _item(
    BuildContext context,
    ZhixinTheme theme, {
    required PdfReadMode value,
    required String label,
    required IconData icon,
  }) {
    final selected = mode == value;
    final colors = theme.colors;
    final fg = selected ? colors.primary : colors.onSurfaceVariant;
    final decoration = ShapeDecoration(
      color: selected ? colors.surfaceSelected : Colors.transparent,
      shape: const RoundedSuperellipseBorder(borderRadius: kCapsuleRadius),
    );
    final duration = context.motionOf(theme.motion.fast);
    final content = ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: _minHeight - _trackPadding * 2,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.md,
          vertical: theme.space.xs,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: fg),
            SizedBox(width: theme.space.xs),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: theme.text.labelCompact.copyWith(
                color: fg,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
    return forui.FTappable.static(
      selected: selected,
      semanticsInMutuallyExclusiveGroup: true,
      behavior: HitTestBehavior.opaque,
      onPress: selected ? null : () => onChanged(value),
      child: duration == Duration.zero
          ? DecoratedBox(decoration: decoration, child: content)
          : AnimatedContainer(
              duration: duration,
              curve: theme.motion.move,
              decoration: decoration,
              child: content,
            ),
    );
  }
}

/// 只在提取的正文不完整时提醒核对。多页解析和进度始终可从“更多”打开。
class PdfPageStateBanner extends StatelessWidget {
  const PdfPageStateBanner({
    super.key,
    required this.assessment,
    required this.missingLocalPdf,
    required this.refining,
    required this.onRefine,
  });

  final PdfPageTextAssessment assessment;
  final bool missingLocalPdf;
  final bool refining;
  final VoidCallback? onRefine;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final empty = assessment.isEmpty;
    final message = empty
        ? missingLocalPdf
              ? '本页没有提取到文字，原件尚未下载。'
              : '本页没有提取到文字。'
        : switch (assessment.sparseReason) {
            PdfSparseReason.garbled => '本页文字可能有乱码。',
            PdfSparseReason.formulaDense => '公式较多，可能有遗漏。',
            PdfSparseReason.shortText || null => '提取的文字较少，正文可能不完整。',
          };
    return DecoratedBox(
      key: ValueKey(
        empty
            ? 'material-pdf-page-state-empty'
            : 'material-pdf-page-state-sparse',
      ),
      decoration: ShapeDecoration(
        color: empty ? colors.surfaceContainerHigh : colors.attentionContainer,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.md,
          vertical: theme.space.sm,
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: theme.space.sm,
          runSpacing: theme.space.xs,
          children: [
            Text(
              message,
              style: theme.text.bodySmall.copyWith(
                color: empty ? colors.onSurface : colors.onAttentionContainer,
              ),
            ),
            if (onRefine != null)
              forui.FButton(
                key: const ValueKey('material-refine-page-button'),
                variant: forui.FButtonVariant.secondary,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: refining ? null : onRefine,
                prefix: const Icon(FLucideIcons.scanText, size: 15),
                child: const Text('精细解析这一页'),
              ),
          ],
        ),
      ),
    );
  }
}

final RegExp _assetUriPattern = RegExp(r'^(?:zhixin-)?asset:([0-9a-f]{64})$');

/// 从材料正文的 Markdown 或 HTML 图片地址中提取本机内容寻址哈希。
@visibleForTesting
String? parseMaterialAssetHash(String url) {
  final match = _assetUriPattern.firstMatch(url.trim());
  return match?.group(1);
}

/// 材料正文的 Markdown 渲染：复用回答区同一套公式、表格、容器、引用与代码渲染，
/// 并按阅读字号（17sp / 1.75）等比抬高各级标题，同时安全处理图片语法。
class MaterialMarkdownBody extends StatelessWidget {
  const MaterialMarkdownBody(
    this.content, {
    super.key,
    this.onOpenOriginal,
    this.inlinePatterns,
  });

  final String content;

  /// 正文里的相对路径图片（如 OCR 语法中的 `imgs/...`）无法直接取图时，点击可切到 PDF 原件。
  final VoidCallback? onOpenOriginal;

  /// 材料页高亮模式传入的扩展行内规则；为空时沿用正文默认规则。
  final List<InlinePattern>? inlinePatterns;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final baseMdTheme = GptMarkdownTheme.of(context);
    final readingMdTheme = baseMdTheme.copyWith(
      h1: baseMdTheme.h1?.copyWith(fontSize: 23),
      h2: baseMdTheme.h2?.copyWith(fontSize: 20),
      h3: baseMdTheme.h3?.copyWith(fontSize: 18),
      h4: baseMdTheme.h4?.copyWith(fontSize: 17),
      h5: baseMdTheme.h5?.copyWith(fontSize: 16),
      h6: baseMdTheme.h6?.copyWith(fontSize: 15),
    );
    return GptMarkdownTheme(
      gptThemeData: readingMdTheme,
      child: MarkdownText(
        content,
        textStyle: theme.text.materialBody.copyWith(
          color: theme.colors.onSurface,
        ),
        htmlTags: zhixinMaterialHtmlTags,
        inlinePatterns: inlinePatterns,
        imageBuilder: _buildMaterialImage,
      ),
    );
  }

  Widget _buildMaterialImage(
    BuildContext context,
    String url,
    double? width,
    double? height,
  ) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final trimmed = url.trim();
    final assetHash = parseMaterialAssetHash(trimmed);
    if (assetHash != null) {
      final path = AppScope.maybeOf(context)?.paths.resolveAsset(assetHash);
      if (path != null) {
        return Padding(
          padding: EdgeInsets.symmetric(vertical: theme.space.tight),
          child: Semantics(
            image: true,
            button: true,
            label: '材料插图，点按查看原图',
            child: GestureDetector(
              onTap: () => showImagePreview(context, path),
              child: ClipRSuperellipse(
                borderRadius: theme.radius.control,
                child: CachedImageFile(
                  path: path,
                  builder: (context, revision) => Image.file(
                    File(path),
                    key: ValueKey('$path#$revision'),
                    width: width,
                    height: height,
                    fit: BoxFit.contain,
                    errorBuilder: (context, error, stack) =>
                        _figurePlaceholder(context),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'http' || uri.scheme == 'https')) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: theme.space.xs),
        child: Semantics(
          button: true,
          child: GestureDetector(
            onTap: () => _openExternalImage(context, uri),
            child: PressFeedback.dim(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: colors.surfaceContainerHigh,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: theme.radius.control,
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: theme.space.md,
                    vertical: theme.space.sm,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        FLucideIcons.externalLink,
                        size: 16,
                        color: colors.primary,
                      ),
                      SizedBox(width: theme.space.xs),
                      Flexible(
                        child: Text(
                          '打开外部图片 · ${uri.host}',
                          semanticsLabel: '在外部应用打开图片，${uri.host}',
                          style: theme.text.bodySmall.copyWith(
                            color: colors.primary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return _figurePlaceholder(context);
  }

  Widget _figurePlaceholder(BuildContext context) {
    const title = '插图暂时无法显示';
    final theme = context.zhixin;
    final colors = theme.colors;
    final openOriginal = onOpenOriginal;
    final card = DecoratedBox(
      decoration: ShapeDecoration(
        color: colors.surfaceContainerHigh,
        shape: RoundedSuperellipseBorder(
          borderRadius: theme.radius.control,
          side: BorderSide(color: colors.outlineVariant, width: 0.75),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.md,
          vertical: theme.space.sm,
        ),
        child: Row(
          children: [
            Icon(FLucideIcons.image, size: 18, color: colors.onSurfaceVariant),
            SizedBox(width: theme.space.sm),
            Expanded(
              child: Text(
                title,
                style: theme.text.bodySmall.copyWith(
                  color: colors.onSurface,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (openOriginal != null) ...[
              SizedBox(width: theme.space.sm),
              Text(
                '查看原件',
                style: theme.text.labelCompact.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.symmetric(vertical: theme.space.tight),
      child: openOriginal == null
          ? card
          : Semantics(
              button: true,
              label: '$title，点按查看原件',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: openOriginal,
                child: PressFeedback.dim(child: card),
              ),
            ),
    );
  }

  static Future<void> _openExternalImage(BuildContext context, Uri uri) async {
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && context.mounted) {
        showToast(context, '没有可以打开这个链接的应用');
      }
    } catch (_) {
      if (context.mounted) showToast(context, '没有可以打开这个链接的应用');
    }
  }
}

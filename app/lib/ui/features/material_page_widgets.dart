import 'dart:io';
import 'dart:math' as math;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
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
import '../shared/workspace_widgets.dart';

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

/// 材料页本页下方的提问输入条：上方写清“关于《…》第 N 页”，输入行与首页、
/// 讨论页共用 [ComposerFrame] 的圆角与胶囊形态。
class MaterialAskComposer extends StatelessWidget {
  const MaterialAskComposer({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.source,
    required this.onSend,
    required this.onCollapse,
  });

  final TextEditingController controller;
  final FocusNode focusNode;

  /// 如“关于《高等数学讲义》第 41 页”；翻页后随当前页更新。
  final ({String title, int pageNo}) source;

  final VoidCallback onSend;
  final VoidCallback onCollapse;

  static forui.FButtonStyleDelta _circleIconStyle(double size) => .delta(
    decoration: .delta([.all(.shapeDelta(shape: const CircleBorder()))]),
    iconContentStyle: .delta(
      constraints: BoxConstraints.tightFor(width: size, height: size),
      padding: const .value(EdgeInsets.zero),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Padding(
      key: const ValueKey('material-ask-panel'),
      padding: EdgeInsets.fromLTRB(
        theme.space.lg,
        theme.space.xs,
        theme.space.lg,
        theme.space.sm,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              theme.space.xs,
              0,
              0,
              theme.space.tight,
            ),
            child: Row(
              children: [
                Icon(FLucideIcons.bookOpen, size: 14, color: colors.primary),
                SizedBox(width: theme.space.xs),
                Expanded(
                  child: ComposerPageLabel(
                    key: const ValueKey('material-ask-context'),
                    source: source,
                  ),
                ),
                forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: onCollapse,
                  child: Text(
                    '收起',
                    style: theme.text.labelMedium.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          ComposerFrame(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: forui.FTextField(
                    control: .managed(controller: controller),
                    focusNode: focusNode,
                    minLines: 1,
                    maxLines: 4,
                    textAlignVertical: TextAlignVertical.center,
                    textInputAction: TextInputAction.send,
                    onSubmit: (_) => onSend(),
                    hint: '输入你的问题',
                    style: .delta(
                      constraints: const BoxConstraints(minHeight: 44),
                      border: .delta([.all(InputBorder.none)]),
                      color: .delta([.all(Colors.transparent)]),
                      // 单行高度 15 * 1.4 = 21，配合 minHeight 44 取上下各 11.5，
                      // 避免多余高度全落在底部导致占位字与正文整体偏上。
                      contentPadding: const .value(
                        EdgeInsets.symmetric(horizontal: 4, vertical: 11.5),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: theme.space.xs),
                Padding(
                  padding: const EdgeInsets.only(top: 2, right: 2, bottom: 2),
                  child: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: controller,
                    builder: (context, value, _) {
                      final canSend = value.text.trim().isNotEmpty;
                      return forui.FButton.icon(
                        variant: forui.FButtonVariant.primary,
                        size: forui.FButtonSizeVariant.sm,
                        semanticsLabel: '发送',
                        semanticsTooltip: '发送',
                        onPress: canSend ? onSend : null,
                        style: _circleIconStyle(40),
                        child: const Icon(FLucideIcons.arrowUp, size: 18),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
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

/// 根据 PDF 文本状态返回页首右侧的精简状态标签；正常文字不额外占位。
Widget? pdfPageStatusTag(PdfPageTextAssessment assessment) =>
    switch (assessment.state) {
      PdfPageTextState.empty => const StatusTag(
        '无文字',
        key: ValueKey('material-pdf-status-tag'),
        tone: TagTone.muted,
        icon: FLucideIcons.scanText,
        animated: false,
      ),
      PdfPageTextState.sparse => switch (assessment.sparseReason) {
        PdfSparseReason.garbled => const StatusTag(
          '异常字符',
          key: ValueKey('material-pdf-status-tag'),
          tone: TagTone.attention,
          icon: FLucideIcons.triangleAlert,
          animated: false,
        ),
        PdfSparseReason.formulaDense => const StatusTag(
          '公式较密',
          key: ValueKey('material-pdf-status-tag'),
          tone: TagTone.attention,
          icon: FLucideIcons.sigma,
          animated: false,
        ),
        PdfSparseReason.shortText || null => const StatusTag(
          '文字较少',
          key: ValueKey('material-pdf-status-tag'),
          tone: TagTone.attention,
          icon: FLucideIcons.alignLeft,
          animated: false,
        ),
      },
      PdfPageTextState.normal => null,
    };

/// PDF 空文字与文字较少/存疑两种状态的状态条，集中承载精细解析与切回原件入口。
class PdfPageStateBanner extends StatelessWidget {
  const PdfPageStateBanner({
    super.key,
    required this.assessment,
    required this.hasLocalPdf,
    required this.missingLocalPdf,
    required this.showingOriginal,
    required this.refining,
    required this.onRefine,
    this.onRefineRange,
    this.onViewOriginal,
  });

  final PdfPageTextAssessment assessment;
  final bool hasLocalPdf;
  final bool missingLocalPdf;
  final bool showingOriginal;
  final bool refining;
  final VoidCallback? onRefine;
  final VoidCallback? onRefineRange;
  final VoidCallback? onViewOriginal;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final isEmpty = assessment.isEmpty;
    final background = isEmpty
        ? colors.surfaceContainerHigh
        : colors.attentionContainer;
    final foreground = isEmpty ? colors.onSurface : colors.onAttentionContainer;
    final secondaryText = isEmpty
        ? colors.onSurfaceVariant
        : colors.onAttentionContainer.withValues(alpha: 0.86);
    final icon = isEmpty
        ? FLucideIcons.scanText
        : switch (assessment.sparseReason) {
            PdfSparseReason.garbled => FLucideIcons.triangleAlert,
            PdfSparseReason.formulaDense => FLucideIcons.sigma,
            PdfSparseReason.shortText || null => FLucideIcons.alignLeft,
          };
    final title = isEmpty
        ? '这一页还没有原文。'
        : switch (assessment.sparseReason) {
            PdfSparseReason.garbled => '可能存在乱码',
            PdfSparseReason.formulaDense => '公式符号较多',
            PdfSparseReason.shortText || null =>
              assessment.charCount == 0
                  ? '本页正文文字极少'
                  : '本页文字较少（${assessment.charCount} 字）',
          };
    final description = isEmpty
        ? hasLocalPdf
              ? '可浏览原件，需要查找或引用时可精细解析。'
              : missingLocalPdf
              ? '本机暂无原件，联网后可精细解析补全。'
              : '可发起精细解析识别内容。'
        : switch (assessment.sparseReason) {
            PdfSparseReason.garbled => '轻量提取可能失真，建议对照原件或精细解析。',
            PdfSparseReason.formulaDense => '轻量提取可能漏掉公式，建议对照原件或精细解析。',
            PdfSparseReason.shortText || null => '可能仅含页眉或图注，可对照原件或精细解析。',
          };
    return DecoratedBox(
      key: ValueKey(
        isEmpty
            ? 'material-pdf-page-state-empty'
            : 'material-pdf-page-state-sparse',
      ),
      decoration: ShapeDecoration(
        color: background,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.md,
          vertical: theme.space.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: theme.space.xs),
                  child: Icon(icon, size: 16, color: foreground),
                ),
                SizedBox(width: theme.space.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.text.labelLarge.copyWith(
                          color: foreground,
                        ),
                      ),
                      Text(
                        description,
                        style: theme.text.bodySmall.copyWith(
                          color: secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: theme.space.tight),
            Wrap(
              spacing: theme.space.xs,
              runSpacing: theme.space.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                forui.FButton(
                  key: const ValueKey('material-refine-page-button'),
                  variant: forui.FButtonVariant.secondary,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: refining ? null : onRefine,
                  prefix: const Icon(FLucideIcons.scanText, size: 15),
                  child: const Text('精细解析这一页'),
                ),
                if (hasLocalPdf && !showingOriginal && onViewOriginal != null)
                  forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    size: forui.FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: onViewOriginal,
                    child: const Text('查看原件'),
                  ),
                if (isEmpty && onRefineRange != null)
                  forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    size: forui.FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: refining ? null : onRefineRange,
                    child: const Text('按范围解析'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// PDF 正常文字状态下的页尾轻提示：不打断正文阅读，仍保留便捷解析入口。
class PdfNormalFooter extends StatelessWidget {
  const PdfNormalFooter({
    super.key,
    required this.assessment,
    required this.refining,
    required this.onRefine,
    this.onRefineRange,
  });

  final PdfPageTextAssessment assessment;
  final bool refining;
  final VoidCallback? onRefine;
  final VoidCallback? onRefineRange;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Column(
      key: const ValueKey('material-pdf-page-state-normal'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HairlineDivider(color: colors.outlineVariant),
        SizedBox(height: theme.space.sm),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: theme.space.sm,
          runSpacing: theme.space.xs,
          children: [
            Text(
              '共 ${assessment.charCount} 字 · 排版、表格或公式有误时可重新识别',
              style: theme.text.bodySmall.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            Wrap(
              spacing: theme.space.xs,
              runSpacing: theme.space.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                forui.FButton(
                  key: const ValueKey('material-refine-page-button'),
                  variant: forui.FButtonVariant.ghost,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: refining ? null : onRefine,
                  prefix: const Icon(FLucideIcons.scanText, size: 15),
                  child: const Text('精细解析这一页'),
                ),
                if (onRefineRange != null)
                  forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    size: forui.FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: refining ? null : onRefineRange,
                    child: const Text('按范围'),
                  ),
              ],
            ),
          ],
        ),
      ],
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
                    errorBuilder: (context, error, stack) => _figurePlaceholder(
                      context,
                      title: '插图未保存到本机',
                      subtitle: null,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: theme.space.xs),
        child: Semantics(
          button: true,
          label: '外链图片未自动加载，点击打开',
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
                          '外链图片：点击打开',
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
    final name = _displayImageName(trimmed);
    return _figurePlaceholder(context, title: '文档插图', subtitle: name);
  }

  Widget _figurePlaceholder(
    BuildContext context, {
    required String title,
    required String? subtitle,
  }) {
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
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.text.bodySmall.copyWith(
                      color: colors.onSurface,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (subtitle != null && subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.caption.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                ],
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

  static String? _displayImageName(String raw) {
    if (raw.isEmpty || raw.startsWith('data:')) return null;
    final clean = raw.split('?').first.split('#').first;
    final base = p.posix.basename(clean.replaceAll('\\', '/')).trim();
    if (base.isEmpty || base == '.' || base == '/') return null;
    return base;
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

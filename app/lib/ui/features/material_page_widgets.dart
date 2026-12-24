import 'dart:math' as math;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../design/zhixin_composer.dart';
import '../design/zhixin_glass.dart';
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
    this.caption,
    this.unit = '页',
  });

  final int pageNo;
  final int totalPages;
  final bool? citationVerified;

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

  /// 玻璃条宽到这个尺寸时排成一行（页码、滑条、核对状态与提问）。
  static const double rowWidth = 520;

  /// 排成一行时玻璃条连同离底边的距离一共占多高，正文按它让出底部。
  static const double rowReserve = 88;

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

    final verified = citationVerified;
    final slider = SliderTheme(
      data: SliderThemeData(
        trackHeight: 4,
        activeTrackColor: colors.primary,
        // 滑条压在玻璃上，主色浅底与玻璃分不开；未走过的一段取控件轮廓色。
        inactiveTrackColor: colors.outline,
        overlayColor: colors.primary.withValues(alpha: 0.12),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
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
    final pageLabel = Text(
      '第 $current $unit',
      key: const ValueKey('material-page-label'),
      style: theme.text.figureSmall.copyWith(color: colors.onSurfaceVariant),
    );
    final verifiedLabel = verified == null
        ? null
        : Text(
            verified ? '引文已核对' : '引文待核实',
            style: theme.text.caption.copyWith(
              height: 1.33,
              fontWeight: FontWeight.w500,
              color: verified ? colors.primary : colors.attention,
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
            if (onAsk == null ||
                constraints.maxWidth >= MaterialPageScrubber.rowWidth) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(18, 6, 8, 6),
                child: Row(
                  children: [
                    pageLabel,
                    if (total > 1) Expanded(child: slider) else const Spacer(),
                    if (onAsk != null && verifiedLabel != null) ...[
                      verifiedLabel,
                      SizedBox(width: theme.space.sm),
                    ],
                    if (onAsk != null) ask,
                  ],
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (total > 1) ...[slider, const SizedBox(height: 2)],
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: theme.space.sm,
                    runSpacing: theme.space.xs,
                    children: [
                      Wrap(
                        spacing: theme.space.sm,
                        runSpacing: theme.space.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [pageLabel, ?verifiedLabel],
                      ),
                      ask,
                    ],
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
        theme.space.page,
        theme.space.xs,
        theme.space.page,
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
                      contentPadding: const .value(
                        EdgeInsets.symmetric(horizontal: 4, vertical: 10),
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

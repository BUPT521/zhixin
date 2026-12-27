/// 学习库共用的行组件：辅助文字样式与材料进度行。
library;

import 'package:material_ui/material_ui.dart' hide Material;

import '../../domain/models/material.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart' show TabScaffold;

/// 列表行里的辅助文字：13 sp，次要文字色。
TextStyle planMetaStyle(ZhixinTheme theme) =>
    theme.text.caption.copyWith(color: theme.colors.onSurfaceVariant);

String libraryTags(List<String> names) =>
    '${names.take(2).join('、')}${names.length > 2 ? ' 等 ${names.length} 个' : ''}';

/// 三类条目共用标题与操作区。除更多按钮外，摘要、状态和进度都响应整行点按。
class LibraryEntryRow extends StatelessWidget {
  const LibraryEntryRow({
    super.key,
    required this.title,
    required this.heroTag,
    required this.onTap,
    this.preview,
    this.leading,
    this.trailing,
    this.footer,
  });

  final String title;
  final String heroTag;
  final VoidCallback onTap;
  final String? preview;
  final Widget? leading;
  final Widget? trailing;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: PressFeedback.dim(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: TabScaffold.hasShortBody(context) ? 6 : 12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (leading != null)
                    Padding(
                      padding: EdgeInsets.only(top: 8, right: theme.space.sm),
                      child: leading,
                    ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 11, bottom: 5),
                      child: ZhixinHero(
                        tag: heroTag,
                        child: Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.text.bodyLarge.copyWith(
                            fontWeight: FontWeight.w600,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ),
                  ),
                  ?trailing,
                ],
              ),
              if (preview != null && preview!.isNotEmpty && preview != title)
                Padding(
                  padding: EdgeInsets.only(bottom: footer == null ? 0 : 6),
                  child: Text(
                    preview!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.text.bodyMedium.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ?footer,
            ],
          ),
        ),
      ),
    );
  }
}

/// 材料的页码与进度线使用同一份阅读位置。Word 按片段计数。
class MaterialProgressRow extends StatelessWidget {
  const MaterialProgressRow({
    super.key,
    required this.material,
    required this.onTap,
    this.trailing,
  });

  final Material material;
  final VoidCallback onTap;

  /// 行尾菜单或附加动作；为空时不占位。
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = planMetaStyle(theme);
    final figureStyle = theme.text.figureSmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final isDocx = material.sourceKind == MaterialSourceKind.docx;
    final unit = isDocx ? '个片段' : '页';
    final total = material.effectiveTotalPages;
    final read = material.lastReadPage;
    // 还没有任何一页时不写“第 1 / 0 页”，也不画进度线，只说明还没有原文。
    final empty = total <= 0;
    // 第 1 页也是新材料的默认位置。无法区分时只说明总页数，不推断阅读进度。
    final showProgress = read > 1 && read <= total;
    final tags = libraryTags(material.tagNames);
    final meta = [
      material.kindLabel,
      if (empty) '还没有原文',
      if (tags.isNotEmpty) tags,
    ].join(' · ');
    final pageSpan = empty
        ? null
        : TextSpan(
            style: muted,
            children: [
              if (showProgress) ...[
                const TextSpan(text: '第 '),
                TextSpan(text: '$read / ', style: figureStyle),
              ],
              TextSpan(text: '$total', style: figureStyle),
              TextSpan(text: ' $unit'),
            ],
          );
    final metaText = Text(
      meta,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: muted,
    );
    return LibraryEntryRow(
      key: ValueKey('material-progress-row-${material.id}'),
      title: material.title,
      heroTag: ZhixinHeroTags.materialTitle(material.id),
      onTap: onTap,
      trailing: trailing,
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (pageSpan == null)
            metaText
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final textScaler = MediaQuery.textScalerOf(context);
                final textDirection = Directionality.of(context);
                final pagePainter = TextPainter(
                  text: pageSpan,
                  maxLines: 1,
                  textScaler: textScaler,
                  textDirection: textDirection,
                )..layout();
                final pageWidth = pagePainter.width;
                pagePainter.dispose();
                // 窄屏或大字号下为元信息留不下可读宽度时改为两行堆叠，避免挤压截断。
                final minMetaWidth =
                    textScaler.scale(theme.text.caption.fontSize ?? 13) * 5.5;
                final stack =
                    pageWidth + theme.space.sm + minMetaWidth >
                    constraints.maxWidth;
                final pageText = Text.rich(
                  pageSpan,
                  maxLines: 1,
                  textAlign: stack ? TextAlign.start : TextAlign.end,
                );
                if (stack) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      metaText,
                      SizedBox(height: theme.space.xs),
                      pageText,
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: metaText),
                    SizedBox(width: theme.space.sm),
                    pageText,
                  ],
                );
              },
            ),
          if (showProgress) ...[
            SizedBox(height: theme.space.sm),
            _ProgressLine(value: read / total),
          ],
        ],
      ),
    );
  }
}

/// 一条细进度线，使用主题色表示上次所在的页码。
class _ProgressLine extends StatelessWidget {
  const _ProgressLine({required this.value});

  static const double _height = 4;
  static const double _minThumbWidth = 4;

  final double value;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final clamped = value.clamp(0.0, 1.0);
    final radius = BorderRadius.circular(_height / 2);
    return SizedBox(
      height: _height,
      child: ClipRRect(
        borderRadius: radius,
        child: ColoredBox(
          color: theme.colors.surfaceContainerHigh,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final minFactor = clamped > 0 && width.isFinite && width > 0
                  ? (_minThumbWidth / width).clamp(0.0, 1.0)
                  : 0.0;
              final widthFactor = clamped > 0 && clamped < minFactor
                  ? minFactor
                  : clamped;
              return FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: widthFactor,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.colors.primary,
                    borderRadius: radius,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

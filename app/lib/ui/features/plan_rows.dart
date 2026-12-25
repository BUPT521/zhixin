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
    this.trailing,
    this.footer,
  });

  final String title;
  final String heroTag;
  final VoidCallback onTap;
  final String? preview;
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
    final isDocx = material.sourceKind == MaterialSourceKind.docx;
    final unit = isDocx ? '个片段' : '页';
    final total = material.effectiveTotalPages;
    final read = material.lastReadPage;
    // 还没有任何一页时不写“第 1 / 0 页”，也不画进度线，只说明还没有原文。
    final empty = total <= 0;
    final ratio = empty ? 0.0 : (read / total).clamp(0.0, 1.0);
    final tags = libraryTags(material.tagNames);
    final meta = [
      material.kindLabel,
      if (empty) '还没有原文',
      if (tags.isNotEmpty) tags,
    ].join(' · ');
    return LibraryEntryRow(
      key: ValueKey('material-progress-row-${material.id}'),
      title: material.title,
      heroTag: ZhixinHeroTags.materialTitle(material.id),
      onTap: onTap,
      trailing: trailing,
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: muted,
              ),
              if (!empty)
                Text(
                  '第 ${read.clamp(1, total)} / $total $unit',
                  style: muted.copyWith(
                    fontFeatures: theme.text.figures.fontFeatures,
                  ),
                ),
            ],
          ),
          if (!empty) ...[
            const SizedBox(height: 8),
            _ProgressLine(value: ratio),
          ],
        ],
      ),
    );
  }
}

/// 一条细进度线，使用主题色表示已读部分。
class _ProgressLine extends StatelessWidget {
  const _ProgressLine({required this.value});

  final double value;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return SizedBox(
      height: 4,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: ColoredBox(
          color: theme.colors.surfaceContainerHigh,
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: value,
            child: ColoredBox(color: theme.colors.primary),
          ),
        ),
      ),
    );
  }
}

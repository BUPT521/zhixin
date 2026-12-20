/// 学习库共用的行组件：辅助文字样式与材料进度行。
///
/// schema 42 起待办不再有目标、说明与截止日期分组，原先的事项行组件随全部事项
/// 页一起删除；记录页仍在使用的材料进度行留在这里。
library;

import 'package:material_ui/material_ui.dart' hide Material;

import '../../domain/models/material.dart';
import '../design/theme.dart';

/// 列表行里的辅助文字：13 sp，次要文字色。
TextStyle planMetaStyle(ZhixinTheme theme) => theme.text.bodySmall.copyWith(
  fontSize: 13,
  color: theme.colors.onSurfaceVariant,
);

/// 一条材料：标题、类型与页数、细进度线，右侧写当前页码。
///
/// 进度线只表示 [Material.lastReadPage] 占 [Material.effectiveTotalPages] 的
/// 比例；解析中与解析失败时改用状态文案，并写明失败原因。标题带共享元素标签，
/// 打开材料详情时与页首标题衔接。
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
    final pending = material.parseStatus == MaterialParseStatus.pending;
    final failed = material.parseStatus == MaterialParseStatus.failed;
    // 还没有任何一页时不写“第 1 / 0 页”，也不画进度线，只说明还没有原文。
    final empty = !pending && !failed && total <= 0;
    final ratio = total <= 0 ? 0.0 : (read / total).clamp(0.0, 1.0);
    final meta = failed
        ? '${material.kindLabel} · 解析失败：导入没有完成，可重新导入'
        : pending
        ? '${material.kindLabel} · 解析中（读取本地文件）'
        : empty
        ? '${material.kindLabel} · 还没有原文'
        : '${material.kindLabel} · $total $unit';
    final end = failed
        ? '解析失败'
        : pending
        ? '解析中'
        : empty
        ? ''
        : '第 ${read.clamp(1, total)} / $total $unit';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: GestureDetector(
            key: ValueKey('material-progress-row-${material.id}'),
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ZhixinHero(
                    tag: ZhixinHeroTags.materialTitle(material.id),
                    child: Text(
                      material.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.bodyLarge.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    meta,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: failed
                        ? muted.copyWith(color: theme.colors.error)
                        : muted,
                  ),
                  if (!pending && !failed && !empty) ...[
                    const SizedBox(height: 8),
                    _ProgressLine(value: ratio),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (end.isNotEmpty) ...[
          const SizedBox(width: 12),
          Text(
            end,
            style: theme.text.bodySmall.copyWith(
              fontSize: 13,
              color: failed
                  ? theme.colors.error
                  : theme.colors.onSurfaceVariant,
              fontFeatures: theme.text.figures.fontFeatures,
            ),
          ),
        ],
        ?trailing,
      ],
    );
  }
}

/// 一条细进度线：底轨取凹陷区颜色，已读部分取主色。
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
        child: Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(color: theme.colors.surfaceContainerHigh),
            ),
            FractionallySizedBox(
              widthFactor: value,
              child: ColoredBox(color: theme.colors.primary),
            ),
          ],
        ),
      ),
    );
  }
}

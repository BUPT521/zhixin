/// 目标页、全部事项与学习库共用的行组件：事项行、材料进度行与截止日期文案。
///
/// 三处列表都不再给每一行套卡片：行内用留白、细线与小号灰字分层，行首圆圈与
/// 右侧日期承担状态。文案与点击区域放在同一处，避免两个页面写出不同的日期
/// 说法或不同的完成动作。
library;

import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material;

import '../../domain/models/material.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart' show monthDay;
import '../../domain/rules/time_policy.dart';
import '../design/theme.dart';

/// 列表行里的辅助文字：13 sp，次要文字色。
TextStyle planMetaStyle(ZhixinTheme theme) => theme.text.bodySmall.copyWith(
  fontSize: 13,
  color: theme.colors.onSurfaceVariant,
);

/// 一条事项在列表右侧的截止文案与是否用正文色加粗。
///
/// 已过期的写具体日期并加粗（设计第 2、4.8 节：逾期不用提醒色）；今天、明天写
/// 相对说法，其余写月日；没有截止日期时右侧留空，靠分组名说明。
({String label, bool overdue}) planDueText(DateTime? dueAt, DateTime now) {
  if (dueAt == null) return (label: '', overdue: false);
  final today = naturalDay(now);
  final day = naturalDay(dueAt);
  final days = day.difference(today).inDays;
  if (days < 0) return (label: monthDay(dueAt), overdue: true);
  if (days == 0) return (label: '今天', overdue: false);
  if (days == 1) return (label: '明天', overdue: false);
  return (label: monthDay(dueAt), overdue: false);
}

/// 事项标题下方的一行：目标名与预计用时，空项不占位。
String planItemMeta(PlanItem item, String? goalName) => [
  if (goalName != null && goalName.isNotEmpty) goalName,
  if (item.estimatedMinutes != null) '预计 ${item.estimatedMinutes} 分钟',
].join(' · ');

/// 一条事项：行首圆圈完成或恢复，中间是标题与目标/用时，右侧是截止日期。
///
/// 点圆圈只改状态，不打开详情；点标题与中间区域打开事项的操作面板。已完成
/// 的事项标题用次要文字色，行首圆圈换成主色实心勾；点圆圈恢复待办。
class PlanItemRow extends StatelessWidget {
  const PlanItemRow({
    super.key,
    required this.item,
    required this.goalName,
    required this.now,
    required this.onToggle,
    required this.onOpen,
  });

  final PlanItem item;

  /// 归属目标的名称；无归属或没有目标时传空，不写“无归属”占一行。
  final String? goalName;

  final DateTime now;
  final VoidCallback onToggle;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final due = planDueText(item.dueAt, now);
    final meta = planItemMeta(item, goalName);
    final done = item.done;
    final muted = planMetaStyle(theme);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Semantics(
          button: true,
          label: done ? '恢复为待办：${item.title}' : '完成事项：${item.title}',
          child: GestureDetector(
            key: ValueKey('plan-item-toggle-${item.id}'),
            behavior: HitTestBehavior.opaque,
            onTap: onToggle,
            child: SizedBox(
              width: 44,
              height: 48,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Icon(
                  done ? FLucideIcons.circleCheck : FLucideIcons.circle,
                  size: 22,
                  color: done
                      ? theme.colors.primary
                      : theme.colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.text.bodyLarge.copyWith(
                      fontWeight: FontWeight.w500,
                      color: done
                          ? theme.colors.onSurfaceVariant
                          : theme.colors.onSurface,
                    ),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: muted,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (due.label.isNotEmpty) ...[
          const SizedBox(width: 12),
          Text(
            due.label,
            style: theme.text.bodySmall.copyWith(
              fontSize: 13,
              color: due.overdue
                  ? theme.colors.onSurface
                  : theme.colors.onSurfaceVariant,
              fontWeight: due.overdue ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ],
    );
  }
}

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
        ? '${material.kindLabel} · 解析失败：上传、解析或保存页图未完成，可重新导入'
        : pending
        ? '${material.kindLabel} · 解析中（上传、解析、保存页图）'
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

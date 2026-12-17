import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../application/plan_service.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/plan_due.dart';
import '../../domain/rules/time_policy.dart';
import '../design/theme.dart';
import '../shared/copy.dart';
import '../shared/workspace_widgets.dart';
import 'plan_actions.dart';
import 'plan_rows.dart';

/// 全部事项的五组列表：已过期、三天内、以后、不设截止与已完成。
///
/// 组名用小号灰字，行与行之间只用细线，不给每一行套卡片；已完成只列最近 7 天
/// 完成的。行首圆圈负责完成或恢复（回执与撤销由 [PlanActions.setStatus] 给出），
/// 点行打开事项操作面板。页面外的读取、加载与错误由 [AllItemsPage] 负责，这里
/// 只按已经拿到的数据排列列表。
class PlanItemsTab extends StatelessWidget {
  const PlanItemsTab({
    super.key,
    required this.overview,
    required this.doneItems,
    required this.actions,
    required this.now,
    this.controller,
  });

  /// 未完成与已暂缓的事项、目标列表；由 `watchOverview` 带来。
  final PlanOverview overview;

  /// 已完成事项（按完成时间倒序）；这里只留下最近 7 天完成的。
  final List<PlanItem> doneItems;

  final PlanActions actions;

  /// 判断逾期、分组与最近 7 天用的当前时刻。
  final DateTime now;

  /// 列表自己的滚动控制器；交给 `DetailScaffold` 以支持状态栏点击回顶。
  final ScrollController? controller;

  static const int recentDoneDays = 7;

  /// 最近 7 天内完成的事项；没有完成时刻的旧数据一并保留，避免悄悄消失。
  List<PlanItem> get _recentDone {
    final cutoff = now.subtract(const Duration(days: recentDoneDays));
    return [
      for (final item in doneItems)
        if (item.completedAt == null || !item.completedAt!.isBefore(cutoff))
          item,
    ];
  }

  /// 把未完成事项按截止日期分进四组；保留 `overview.items` 原有的顺序。
  ({
    List<PlanItem> overdue,
    List<PlanItem> soon,
    List<PlanItem> later,
    List<PlanItem> undated,
  })
  _sortOpen() {
    final overdue = <PlanItem>[];
    final soon = <PlanItem>[];
    final later = <PlanItem>[];
    final undated = <PlanItem>[];
    final today = naturalDay(now);
    for (final item in overview.items) {
      final due = item.dueAt;
      if (due == null) {
        undated.add(item);
        continue;
      }
      if (planItemOverdue(due, now)) {
        overdue.add(item);
        continue;
      }
      final days = naturalDay(due).difference(today).inDays;
      if (days <= 3) {
        soon.add(item);
      } else {
        later.add(item);
      }
    }
    return (overdue: overdue, soon: soon, later: later, undated: undated);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final groups = _sortOpen();
    final done = _recentDone;
    final sections = <({String title, List<PlanItem> items})>[
      (title: '已过期', items: groups.overdue),
      (title: '三天内', items: groups.soon),
      (title: '以后', items: groups.later),
      (title: '不设截止', items: groups.undated),
      (title: '已完成', items: done),
    ].where((section) => section.items.isNotEmpty).toList(growable: false);

    if (sections.isEmpty) {
      return ListView(
        controller: controller,
        padding: theme.space.scrollInsets(
          context,
          top: theme.space.sm,
          bottom: theme.space.xl,
        ),
        children: const [
          EmptyCard(
            icon: FLucideIcons.listChecks,
            title: emptyPlanItems,
            description: '点右上角加号新建一项，或接受讨论中的下一步建议。',
          ),
        ],
      );
    }

    final children = <Widget>[];
    for (var index = 0; index < sections.length; index++) {
      final section = sections[index];
      children.add(
        Padding(
          padding: EdgeInsets.only(
            top: index == 0 ? 0 : theme.space.sectionTop,
            bottom: theme.space.xs,
            left: 2,
          ),
          child: Text(
            section.title,
            style: theme.text.labelLarge.copyWith(
              fontSize: 13,
              color: theme.colors.onSurfaceVariant,
              fontWeight: FontWeight.w400,
            ),
          ),
        ),
      );
      for (final item in section.items) {
        children.add(
          PlanItemRow(
            key: ValueKey('all-item-${item.id}'),
            item: item,
            goalName: item.goalId == null
                ? null
                : actions.goalName(item.goalId),
            now: now,
            onToggle: () => actions.setStatus(
              item,
              item.done ? PlanItemStatus.todo : PlanItemStatus.done,
            ),
            onOpen: () => actions.openItem(item),
          ),
        );
        children.add(
          SizedBox(
            height: 1,
            child: ColoredBox(color: theme.colors.outlineVariant),
          ),
        );
      }
    }

    return ListView(
      controller: controller,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: theme.space.scrollInsets(
        context,
        top: theme.space.xs,
        bottom: theme.space.xl,
      ),
      children: children,
    );
  }
}

import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../application/plan_service.dart';
import '../../domain/models/study.dart';
import 'plan_actions.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_menu.dart';

/// 安排页的目标页签：进行中、已暂停与已结束的目标。
///
/// 页签只接收一周数据与写入动作，暂停与结束的确认都在 [PlanActions] 里。
class PlanGoalsTab extends StatelessWidget {
  const PlanGoalsTab({
    super.key,
    required this.week,
    required this.actions,
    this.controller,
  });

  final PlanOverview week;
  final PlanActions actions;

  /// 这个页签自己的滚动控制器；页面把它交给 `TabScaffold`，状态栏点击回顶因此
  /// 只作用于当前页签。
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return CustomScrollView(
      key: const PageStorageKey<String>('plan-tab-2'),
      controller: controller,
      slivers: [
        // 左右边距由页面在每一页的外层给出，页签整幅滑进滑出；这里只留上下的间隔。
        SliverPadding(
          padding: EdgeInsets.only(
            top: theme.space.xs,
            bottom: theme.space.section + MediaQuery.paddingOf(context).bottom,
          ),
          sliver: SliverMainAxisGroup(slivers: _slivers(theme)),
        ),
      ],
    );
  }

  List<Widget> _slivers(ZhixinTheme theme) {
    final header = <Widget>[
      SectionHeading(
        first: true,
        title: '学习目标',
        subtitle: '多个目标可以同时进行',
        action: SectionLink(
          label: '新建',
          icon: FLucideIcons.plus,
          onPressed: () => actions.addGoal(),
        ),
      ),
      if (week.goals.isEmpty)
        const EmptyCard(
          icon: FLucideIcons.flag,
          title: '按需要建立目标',
          description: '持续学习的相关事项可以归入目标，独立问题单独保留。',
        ),
    ];
    return [
      SliverList.builder(
        itemCount: header.length,
        itemBuilder: (context, index) => header[index],
      ),
      if (week.goals.isNotEmpty)
        SliverGroupCard(
          itemCount: week.goals.length,
          dividerIndent: LeadingIcon.indent(theme),
          itemBuilder: (context, index) => _goalRow(theme, week.goals[index]),
        ),
    ];
  }

  Widget _goalRow(ZhixinTheme theme, LearningGoal goal) {
    final paused = goal.status == LearningGoalStatus.paused;
    final scope = goal.description.trim();
    // 长按菜单与行尾菜单用同一份动作：条件与文案只写一次，增删一条动作时两处
    // 不会分叉。
    final commands =
        <({String label, IconData icon, bool destructive, VoidCallback run})>[
          (
            label: '主动复习',
            icon: FLucideIcons.listChecks,
            destructive: false,
            run: () => actions.startReview(goal),
          ),
          if (goal.active)
            (
              label: '暂停目标',
              icon: FLucideIcons.pause,
              destructive: false,
              run: () => actions.pauseGoal(goal),
            ),
          if (paused)
            (
              label: '恢复目标',
              icon: FLucideIcons.play,
              destructive: false,
              run: () => actions.resumeGoal(goal),
            ),
          if (goal.active || paused)
            (
              label: '标记结束',
              icon: FLucideIcons.circleCheck,
              destructive: false,
              run: () => actions.closeGoal(goal),
            ),
          (
            label: '编辑目标',
            icon: FLucideIcons.pencil,
            destructive: false,
            run: () => actions.editGoal(goal),
          ),
          (
            label: '删除目标',
            icon: FLucideIcons.trash2,
            destructive: true,
            run: () => actions.deleteGoal(goal),
          ),
        ];
    return ZhixinInteractiveRow(
      rowKey: ValueKey('plan-goal-row-${goal.id}'),
      clipRadius: BorderRadius.zero,
      previewTitle: goal.title,
      previewSubtitle: [
        goal.status.label,
        if (goal.targetDate != null) '截止 ${goal.targetDate}',
      ].join(' · '),
      leadingSwipe: goal.active
          ? ZhixinSwipeAction(
              label: '暂停',
              icon: FLucideIcons.pause,
              onTriggered: () => actions.pauseGoal(goal),
            )
          : paused
          ? ZhixinSwipeAction(
              label: '恢复',
              icon: FLucideIcons.play,
              onTriggered: () => actions.resumeGoal(goal),
            )
          : ZhixinSwipeAction(
              label: '编辑',
              icon: FLucideIcons.pencil,
              onTriggered: () => actions.editGoal(goal),
            ),
      trailingSwipe: ZhixinSwipeAction(
        label: '删除',
        icon: FLucideIcons.trash2,
        destructive: true,
        onTriggered: () => actions.deleteGoal(goal),
      ),
      contextActions: [
        for (final command in commands)
          ZhixinContextAction(
            label: command.label,
            icon: command.icon,
            destructive: command.destructive,
            onSelected: command.run,
          ),
      ],
      child: GroupRow(
        leading: LeadingIcon(
          FLucideIcons.flag,
          tone: goal.active
              ? TagTone.accent
              : paused
              ? TagTone.attention
              : TagTone.muted,
        ),
        title: goal.title,
        titleWidget: Text(goal.title),
        subtitleWidget: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TagRow(
              children: [
                StatusTag(
                  goal.status.label,
                  tone: goal.active
                      ? TagTone.accent
                      : paused
                      ? TagTone.attention
                      : TagTone.muted,
                ),
                if (goal.targetDate != null)
                  StatusTag(
                    '截止 ${goal.targetDate}',
                    icon: FLucideIcons.calendar,
                  ),
              ],
            ),
            if (scope.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: theme.space.xs),
                child: Text(
                  scope,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ),
        // 目标没有单独的详情页，改动都在行尾菜单与左右滑里，整行因此不接点按。
        onPress: null,
        mutedWhenDisabled: false,
        suffix: moreMenu(
          items: [
            for (final command in commands)
              ZhixinMenuItem(label: command.label, onSelected: command.run),
          ],
        ),
      ),
    );
  }
}

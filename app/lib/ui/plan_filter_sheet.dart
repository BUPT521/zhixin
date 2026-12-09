import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../app_scope.dart';
import '../application/plan_search.dart';
import '../domain/models/study.dart';
import '../domain/rules/time_policy.dart' show naturalDay;
import 'date_time_dialogs.dart';
import 'format.dart';
import 'workspace_widgets.dart';
import 'zhixin_sheet.dart';
import 'zhixin_sheet_options.dart';

/// 安排页与查找页共用的筛选面板：目标归属、状态与截止日期各一组单选。
///
/// 三个条件放在同一张面板里，用户不必先判断该去哪一枚筛选按钮；打开面板的按钮
/// 由调用方按“是否生效”着色，选中一项就生效并收起，改一个条件不需要再点一次
/// “完成”。已经筛过时，面板标题右侧给出“清除”。两个页面改的是同一份条件，
/// 所以在查找页里改完，回到安排页看到的列表也随之收窄。
Future<void> showPlanFilterSheet(
  BuildContext context, {
  required List<LearningGoal> goals,
  required PlanFilter filter,
  required ValueChanged<PlanFilter> onSelected,
}) async {
  await showZhixinSheet<void>(
    context: context,
    title: '筛选安排',
    subtitle: '按目标归属、状态与截止日期筛选；已完成事项同样适用。',
    trailing: filter.isActive
        ? Builder(
            builder: (sheetContext) => forui.FButton(
              key: const ValueKey('plan-filter-clear'),
              variant: forui.FButtonVariant.ghost,
              size: forui.FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: () {
                Navigator.of(sheetContext).pop();
                onSelected(PlanFilter.none);
              },
              child: const Text('清除'),
            ),
          )
        : null,
    detents: const [0.78, 0.92],
    builder: (sheetContext) {
      final theme = sheetContext.zhixin;
      final now = AppScope.of(sheetContext).timePolicy.now;
      final today = naturalDay(now);
      final tomorrow = DateTime(today.year, today.month, today.day + 1);
      void close() => Navigator.of(sheetContext).pop();
      void choose(PlanFilter next) {
        close();
        onSelected(next);
      }

      final picked = filter.day;
      final custom =
          picked != null &&
          !_sameDay(picked, today) &&
          !_sameDay(picked, tomorrow);

      // 三组按“状态、截止日期、目标归属”排：目标可能有很多个，放最后，滚动也先
      // 停在常用的两组上。
      return ListView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.only(bottom: theme.space.lg),
        children: [
          const ZhixinSheetSection(first: true, title: '状态'),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('plan-filter-status-all'),
                title: '全部状态',
                selected: filter.status == null,
                onPress: () => choose(filter.withStatus(null)),
              ),
              for (final status in const [
                PlanItemStatus.todo,
                PlanItemStatus.doing,
                PlanItemStatus.deferred,
                PlanItemStatus.done,
              ])
                ZhixinSheetOption(
                  key: ValueKey('plan-filter-status-${status.value}'),
                  title: status.label,
                  selected: filter.status == status,
                  onPress: () => choose(filter.withStatus(status)),
                ),
            ],
          ),
          const ZhixinSheetSection(title: '截止日期', description: '只筛有截止日期的事项。'),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('plan-filter-day-all'),
                title: '全部日期',
                selected: picked == null,
                onPress: () => choose(filter.withDay(null)),
              ),
              ZhixinSheetOption(
                key: const ValueKey('plan-filter-day-today'),
                title: '今天',
                selected: picked != null && _sameDay(picked, today),
                onPress: () => choose(filter.withDay(today)),
              ),
              ZhixinSheetOption(
                key: const ValueKey('plan-filter-day-tomorrow'),
                title: '明天',
                selected: picked != null && _sameDay(picked, tomorrow),
                onPress: () => choose(filter.withDay(tomorrow)),
              ),
              ZhixinSheetOption(
                key: const ValueKey('plan-filter-day-pick'),
                title: custom ? dateText(picked) : '选择日期…',
                icon: FLucideIcons.calendarDays,
                selected: custom,
                onPress: () async {
                  final day = await showZhixinDatePicker(
                    context: sheetContext,
                    initialDate: picked ?? now,
                    firstDate: DateTime(now.year - 10),
                    lastDate: DateTime(now.year + 10, 12, 31),
                  );
                  if (day == null || !sheetContext.mounted) return;
                  choose(filter.withDay(day));
                },
              ),
            ],
          ),
          const ZhixinSheetSection(title: '目标归属'),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('plan-filter-goal-all'),
                title: '全部',
                selected: filter.goalId == null && !filter.unassignedOnly,
                onPress: () => choose(filter.withGoal()),
              ),
              ZhixinSheetOption(
                key: const ValueKey('plan-filter-goal-unassigned'),
                title: '无归属',
                selected: filter.unassignedOnly,
                onPress: () => choose(filter.withGoal(unassigned: true)),
              ),
              for (final goal in goals)
                ZhixinSheetOption(
                  key: ValueKey('plan-filter-goal-${goal.id}'),
                  title: goal.title,
                  selected: filter.goalId == goal.id,
                  onPress: () => choose(filter.withGoal(goalId: goal.id)),
                ),
            ],
          ),
        ],
      );
    },
  );
}

bool _sameDay(DateTime left, DateTime right) =>
    left.year == right.year &&
    left.month == right.month &&
    left.day == right.day;

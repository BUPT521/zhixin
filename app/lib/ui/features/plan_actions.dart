import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/plan_service.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/plan_due.dart';
import '../../domain/rules/time_format.dart' show formatDate;
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import 'goal_dialog.dart';
import '../shared/goal_picker.dart';
import 'focus_timer_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/haptics.dart';
import 'plan_dialogs.dart';
import '../shared/undo_feedback.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';

/// 从事项打开学习页；页面把导航入口传进来，动作层不依赖 navigation.dart，
/// 也就不会经由导航模块反向依赖页面。
typedef PlanOpenStudy = Future<void> Function(
  BuildContext context,
  PlanItem item,
);

/// 打开一条已有讨论。
typedef PlanOpenDiscussion = Future<void> Function(
  BuildContext context,
  String conversationId, {
  String? planItemId,
});

/// 事项面板选中的命令：跳转与改状态各一条，不再用字符串约定动作。
///
/// 面板把命令交回页面，由 [PlanActions.openItem] 分派；写成枚举之后，增删一条
/// 命令时编译器会检查分派是否补齐，字符串拼错不会静默变成“什么都不做”。
enum _ItemCommand {
  study,
  redo,
  capture,
  source,
  start,
  complete,
  defer,
  restore,
  focus,
  edit,
  delete,
}

/// 事项的写入动作：全部事项、目标页与详情面板只负责排列界面，对话框、服务调用与回执都走这里。
///
/// 动作使用页面传入的数据与导航回调，写入后的数据由页面订阅更新。
class PlanActions {
  PlanActions({
    required this.context,
    required this.week,
    required this.goalName,
    required this.openStudy,
    required this.redo,
    required this.captureForItem,
    required this.openDiscussion,
    required this.startReview,
  });

  /// 页面传进来的上下文；每次重建都换一份，对话框与提示都从这里取主题。
  final BuildContext context;

  /// 页面当前这一周的数据；为空表示首读还没有完成。
  final PlanOverview? week;

  /// 事项所属目标的名称；目标已删除或没有归属时给出说明。
  final String? Function(String? goalId) goalName;

  /// 打开学习页、重做、录题或来源讨论；导航入口由页面注入。
  final PlanOpenStudy openStudy;
  final PlanOpenStudy redo;
  final PlanOpenStudy captureForItem;
  final PlanOpenDiscussion openDiscussion;

  /// 按目标开始一轮主动复习；题目在进入第一题前固定。
  final Future<void> Function(LearningGoal goal) startReview;

  /// 新建事项；对话框里没有选择目标时写入无归属的事项。归属选项只列进行中的
  /// 目标，已暂停与已结束的目标不再接受新事项。
  Future<void> addItem() => createItem(context, goals: _goalOptionsFor(null));

  static Future<void> linkRecord(
    BuildContext context,
    String? conversationId, {
    String? questionId,
  }) async {
    try {
      final scope = AppScope.of(context);
      final data = await scope.study.plan.loadOverview();
      if (!context.mounted) return;
      final items = data.items.where(
        (item) =>
            item.open && item.questionId == null && item.conversationId == null,
      );
      if (items.isEmpty) {
        showToast(context, '没有可关联的事项，请先在全部事项中新建事项');
        return;
      }
      final selected = await showZhixinSheet<PlanItem>(
        context: context,
        title: '关联已有事项',
        subtitle: '选择尚未关联内容的待办或进行中事项。记录和事项各自的目标保持不变。',
        detents: const [0.6, 0.9],
        builder: (sheet) => ZhixinSheetList(
          children: [
            GroupCard(
              children: [
                for (final item in items)
                  ZhixinSheetOption(
                    title: item.title,
                    subtitle: [
                      goalNameOf(data.goals, item.goalId),
                      item.status.label,
                      if (item.dueAt case final due?) '截止 ${dateText(due)}',
                      if (item.note.isNotEmpty) item.note,
                    ].join(' · '),
                    onPress: () => Navigator.pop(sheet, item),
                  ),
              ],
            ),
          ],
        ),
      );
      if (!context.mounted || selected == null) return;
      final result = await scope.study.plan.linkTarget(
        selected.id,
        conversationId: conversationId,
        questionId: questionId,
      );
      if (!context.mounted) return;
      final receiptId = result.receiptId;
      if (receiptId != null) {
        showActionToast(
          context,
          '已关联“${selected.title}”',
          label: '撤销',
          onPressed: () => undoCommitWithFeedback(context, receiptId),
        );
      } else if (result.changed) {
        showToast(context, '已关联“${selected.title}”');
      }
    } catch (error, stack) {
      if (context.mounted) {
        showFailureToast(
          context,
          error,
          stack,
          action: '关联已有事项',
          kind: 'plan_link_record',
          kept: '原有记录和事项保留',
        );
      }
    }
  }

  static Future<void> createItem(
    BuildContext context, {
    List<LearningGoal>? goals,
    String? initialGoalId,
    String? conversationId,
    String? questionId,
    String? materialId,
    int? pageNo,
    String? suggestedTitle,
  }) async {
    try {
      final plan = AppScope.of(context).study.plan;
      final options = goals ?? await plan.activeGoals();
      if (!context.mounted) return;
      final draft = await showZhixinDialog<ItemDraft>(
        context: context,
        builder: (_) => ItemDialog(
          goals: options,
          suggestedTitle: suggestedTitle,
          initialGoalId: initialGoalId,
        ),
      );
      if (draft == null || !context.mounted) return;
      await plan.addItem(
        conversationId: conversationId,
        questionId: questionId,
        materialId: materialId,
        pageNo: pageNo,
        title: draft.title,
        goalId: draft.goalId,
        note: draft.note,
        dueAt: draft.dueAt,
        minutes: draft.minutes,
      );
      if ((conversationId != null || questionId != null) && context.mounted) {
        showToast(context, '已保存到全部事项，可从全部事项回到原题');
      }
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '保存学习事项',
        kind: 'plan_item_save',
        kept: '事项没有创建',
      );
    }
  }

  /// 新建目标；结束日期可以不填。
  Future<void> addGoal() async {
    final draft = await showGoalDialog(context);
    if (draft == null || !context.mounted) return;
    try {
      await AppScope.of(context).study.plan.addGoal(
        title: draft.title,
        description: draft.scope,
        targetDate: draft.dueDate == null ? null : formatDate(draft.dueDate!),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '保存目标',
        kind: 'plan_goal_save',
        kept: '目标没有创建',
      );
    }
  }

  /// 修改一项事项的标题、说明、归属、截止日期与预计用时。
  ///
  /// 已经建立的系统学习步骤不在这里改：顺序与页码由学习计划决定，入口给一句
  /// 说明，不再弹一个保存不了的对话框。
  Future<void> editItem(PlanItem item) async {
    final draft = await showZhixinDialog<ItemDraft>(
      context: context,
      builder: (_) =>
          ItemDialog(goals: _goalOptionsFor(item.goalId), initial: item),
    );
    if (draft == null || !context.mounted) return;
    try {
      final result = await AppScope.of(context).study.plan.updateItem(
        id: item.id,
        title: draft.title,
        goalId: draft.goalId,
        note: draft.note,
        dueAt: draft.dueAt,
        estimatedMinutes: draft.minutes,
      );
      if (!context.mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) return;
      showActionToast(
        context,
        '已修改事项',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '修改学习事项',
        kind: 'plan_item_update',
        kept: '事项保持原来的内容',
      );
    }
  }

  /// 删除一项事项；由它开始的学习记录保留，提示条提供撤销。
  Future<void> deleteItem(PlanItem item) async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除「${item.title}」',
      content: const Text('删除后这项事项从全部事项里消失，由它开始的学习记录与作答保留。可以在提示条里撤销。'),
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !context.mounted) return;
    try {
      final result = await AppScope.of(context).study.plan.deleteItem(item.id);
      if (!context.mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) return;
      showActionToast(
        context,
        '已删除事项',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '删除学习事项',
        kind: 'plan_item_delete',
        kept: '事项还在全部事项里',
      );
    }
  }

  /// 修改目标；暂停、恢复与结束仍走各自的菜单项。
  Future<void> editGoal(LearningGoal goal) async {
    final draft = await showGoalDialog(context, initial: goal);
    if (draft == null || !context.mounted) return;
    try {
      final result = await AppScope.of(context).study.plan.updateGoal(
        id: goal.id,
        title: draft.title,
        description: draft.scope,
        targetDate: draft.dueDate == null ? null : formatDate(draft.dueDate!),
      );
      if (!context.mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) return;
      showActionToast(
        context,
        '已修改目标',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '修改目标',
        kind: 'plan_goal_update',
        kept: '目标的名称、范围与截止日期保持原样',
      );
    }
  }

  /// 删除目标；已有讨论、事项与材料保留并变为无归属。
  Future<bool> deleteGoal(LearningGoal goal) async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除目标「${goal.title}」',
      content: const Text('这个目标下的讨论、事项与材料会保留，归属变为无归属；系统学习计划也保留。可以在提示条里撤销。'),
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !context.mounted) return false;
    try {
      final result = await AppScope.of(context).study.plan.deleteGoal(goal.id);
      if (!context.mounted) return false;
      final receiptId = result.receiptId;
      if (receiptId == null) return true;
      showActionToast(
        context,
        '已删除目标',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
      return true;
    } catch (error, stack) {
      if (!context.mounted) return false;
      showFailureToast(
        context,
        error,
        stack,
        action: '删除目标',
        kind: 'plan_goal_delete',
        kept: '目标、讨论与事项都还在',
      );
      return false;
    }
  }

  /// 暂停目标并提供撤销。
  Future<bool> pauseGoal(LearningGoal goal) async {
    try {
      final result = await AppScope.of(context).study.plan.pauseGoal(goal.id);
      if (!context.mounted) return false;
      final receiptId = result.receiptId;
      if (receiptId != null) {
        showActionToast(
          context,
          '已暂停目标',
          label: '撤销',
          onPressed: () => undoCommitWithFeedback(context, receiptId),
        );
      }
      return true;
    } catch (error, stack) {
      if (!context.mounted) return false;
      showFailureToast(
        context,
        error,
        stack,
        action: '暂停目标',
        kind: 'plan_goal_pause',
      );
      return false;
    }
  }

  /// 恢复暂停的目标；恢复后可继续使用该目标，提示条可以撤销。
  Future<void> resumeGoal(LearningGoal goal) async {
    try {
      final result = await AppScope.of(context).study.plan.resumeGoal(goal.id);
      if (!context.mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) return;
      showActionToast(
        context,
        '已恢复目标',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '恢复目标',
        kind: 'plan_goal_resume',
        kept: '目标状态没有改动',
      );
    }
  }

  /// 结束目标之前先说明影响；已有讨论、事项与学习结果都保留，提示条可以撤销。
  Future<bool> closeGoal(LearningGoal goal) async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '结束「${goal.title}」',
      content: const Text('结束目标后，已有讨论、事项和学习结果会继续保留。'),
      confirmLabel: '结束',
    );
    if (!confirmed || !context.mounted) return false;
    try {
      final result = await AppScope.of(context).study.plan.closeGoal(goal.id);
      if (!context.mounted) return false;
      final receiptId = result.receiptId;
      if (receiptId == null) return true;
      showActionToast(
        context,
        '已结束目标',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
      return true;
    } catch (error, stack) {
      if (!context.mounted) return false;
      showFailureToast(
        context,
        error,
        stack,
        action: '结束目标',
        kind: 'plan_goal_close',
        kept: '目标与记录保持原样',
      );
      return false;
    }
  }

  /// 修改事项状态；写入之后的数据由订阅带回，提示条给出撤销。
  Future<void> setStatus(PlanItem item, PlanItemStatus status) async {
    try {
      final result = await AppScope.of(context).study.plan
          .setStatus(item.id, status);
      if (status == PlanItemStatus.done) {
        ZhixinHaptics.medium();
      }
      if (!context.mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) return;
      showActionToast(
        context,
        _statusMessage(item, status),
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '修改事项状态',
        kind: 'plan_item_status',
        kept: '事项状态没有改动',
      );
    }
  }

  String _statusMessage(PlanItem item, PlanItemStatus status) =>
      switch (status) {
        PlanItemStatus.done => '已完成事项',
        PlanItemStatus.deferred => '已暂缓事项',
        PlanItemStatus.todo => '已恢复为待办',
        PlanItemStatus.doing => '已标记进行中',
        PlanItemStatus.unknown => '已更新事项状态',
      };

  /// 修改优先顺序；0 表示不标优先，提示条给出撤销。
  Future<void> setPriority(PlanItem item, int priority) async {
    try {
      final result = await AppScope.of(context).study.plan
          .setPriority(item.id, priority);
      if (!context.mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) return;
      showActionToast(
        context,
        '已调整优先顺序',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '修改优先顺序',
        kind: 'plan_item_priority',
        kept: '优先顺序没有改动',
      );
    }
  }

  /// 归属选项：新建时只列进行中的目标；修改时把事项原来的目标一并保留，即使
  /// 它已暂停或结束，否则下拉框里没有这一项，看起来像没有归属，保存还会清掉它。
  List<LearningGoal> _goalOptionsFor(String? currentGoalId) {
    final data = week;
    if (data == null) return const [];
    return data.goals
        .where((goal) => goal.active || goal.id == currentGoalId)
        .toList(growable: false);
  }

  /// 打开事项的操作面板，按用户选择跳转或改状态。
  Future<void> openItem(PlanItem item) async {
    final canLink =
        item.open && item.questionId == null && item.conversationId == null;
    final hasTarget =
        item.questionId != null ||
        item.conversationId != null ||
        item.materialId != null;
    var canRedo = false;
    if (item.questionId case final questionId? when !item.done) {
      try {
        final view = await AppScope.of(context).chat.learning
            .loadQuestion(questionId);
        canRedo =
            item.open &&
            view.openAttempt == null &&
            view.attempts.any((attempt) => attempt.submitted);
      } catch (error, stack) {
        if (context.mounted) {
          showFailureToast(
            context,
            error,
            stack,
            action: '读取复查状态',
            kind: 'plan_redo_read',
          );
        }
      }
      if (!context.mounted) return;
    }
    final action = await showZhixinSheet<_ItemCommand>(
      context: context,
      builder: (sheetContext) {
        final theme = sheetContext.zhixin;
        Widget fact(IconData icon, String text) => Padding(
          padding: EdgeInsets.only(top: theme.space.sm),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 16, color: theme.colors.onSurfaceVariant),
              SizedBox(width: theme.space.sm),
              Expanded(child: Text(text, style: theme.text.bodyMedium)),
            ],
          ),
        );
        final navigation = <Widget>[
          if (canRedo)
            forui.FButton(
              onPress: () => Navigator.pop(sheetContext, _ItemCommand.redo),
              prefix: const Icon(FLucideIcons.rotateCcw),
              child: const Text('复查（先不看上次）'),
            ),
          if (canLink)
            forui.FButton(
              onPress: () => Navigator.pop(sheetContext, _ItemCommand.capture),
              prefix: const Icon(FLucideIcons.imagePlus),
              child: const Text('贴一道题'),
            ),
          if (item.conversationId != null)
            forui.FButton(
              variant: forui.FButtonVariant.outline,
              mainAxisSize: MainAxisSize.min,
              onPress: () => Navigator.pop(sheetContext, _ItemCommand.source),
              prefix: const Icon(FLucideIcons.messageCircle),
              child: const Text('打开来源讨论'),
            ),
        ];
        final status = <Widget>[
          if (item.status == PlanItemStatus.todo)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: () => Navigator.pop(sheetContext, _ItemCommand.start),
              child: const Text('标记进行中'),
            ),
          if (item.open)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: () => Navigator.pop(sheetContext, _ItemCommand.complete),
              prefix: const Icon(FLucideIcons.check),
              child: const Text('完成事项'),
            ),
          // 已完成与已暂缓的事项都从这里回到待办；列表行里的菜单提供同一条命令。
          if (!item.open)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: () => Navigator.pop(sheetContext, _ItemCommand.restore),
              child: const Text('恢复待办'),
            ),
          if (item.status != PlanItemStatus.deferred)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: () => Navigator.pop(sheetContext, _ItemCommand.defer),
              prefix: const Icon(FLucideIcons.clock),
              child: const Text('暂缓'),
            ),
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: () => Navigator.pop(sheetContext, _ItemCommand.focus),
            prefix: const Icon(FLucideIcons.timer),
            child: const Text('开始专注'),
          ),
        ];
        final maintenance = <Widget>[
          forui.FButton(
            variant: forui.FButtonVariant.outline,
            mainAxisSize: MainAxisSize.min,
            onPress: () => Navigator.pop(sheetContext, _ItemCommand.edit),
            child: const Text('编辑事项'),
          ),
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: () => Navigator.pop(sheetContext, _ItemCommand.delete),
            child: const Text('删除事项'),
          ),
        ];
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            theme.space.xl,
            0,
            theme.space.xl,
            theme.space.xl,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TagRow(
                children: [
                  StatusTag(
                    goalName(item.goalId) ?? '',
                    icon: FLucideIcons.flag,
                  ),
                  StatusTag(
                    item.status.label,
                    tone: item.open ? TagTone.accent : TagTone.muted,
                  ),
                ],
              ),
              SizedBox(height: theme.space.sm),
              Text(item.title, style: theme.text.headlineSmall),
              if (item.pageNo != null)
                fact(FLucideIcons.bookOpen, '关联第 ${item.pageNo} 页'),
              if (item.dueAt case final due?)
                fact(
                  FLucideIcons.calendar,
                  '截止于 ${dateText(due)}'
                  '${planItemOverdue(due, AppScope.of(context).timePolicy.now) ? ' · 已过期' : ''}',
                ),
              if (item.estimatedMinutes != null)
                fact(FLucideIcons.timer, '预计 ${item.estimatedMinutes} 分钟'),
              if (!item.open)
                fact(
                  FLucideIcons.circleCheck,
                  '状态：${item.status.label}'
                  '${item.completedAt == null ? '' : '，完成于 ${shortTime(item.completedAt!)}'}',
                ),
              if (item.note.isNotEmpty) ...[
                SizedBox(height: theme.space.md),
                Container(
                  width: double.infinity,
                  padding: EdgeInsets.all(theme.space.md),
                  decoration: ShapeDecoration(
                    color: theme.colors.surfaceContainerHigh,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: theme.radius.card,
                    ),
                  ),
                  child: Text(item.note, style: theme.text.bodyMedium),
                ),
              ],
              SizedBox(height: theme.space.page),
              if (hasTarget) ...[
                forui.FButton(
                  onPress: () =>
                      Navigator.pop(sheetContext, _ItemCommand.study),
                  prefix: const Icon(FLucideIcons.play),
                  child: Text(item.questionId != null ? '回到原题' : '打开关联内容'),
                ),
                SizedBox(height: theme.space.sm),
              ],
              if (navigation.isNotEmpty)
                Wrap(spacing: 8, runSpacing: 8, children: navigation),
              if (status.isNotEmpty) ...[
                SizedBox(height: context.zhixin.space.gap),
                Wrap(spacing: 4, runSpacing: 4, children: status),
              ],
              SizedBox(height: context.zhixin.space.gap),
              Wrap(spacing: 4, runSpacing: 4, children: maintenance),
            ],
          ),
        );
      },
    );
    if (!context.mounted || action == null) return;
    // 从学习页或讨论页返回之后不再重读，订阅已经带回写入的结果。
    switch (action) {
      case _ItemCommand.capture:
        await captureForItem(context, item);
      case _ItemCommand.redo:
        await redo(context, item);
      case _ItemCommand.study:
        await openStudy(context, item);
      case _ItemCommand.source:
        await openDiscussion(
          context,
          item.conversationId!,
          planItemId: item.id,
        );
      case _ItemCommand.start:
        await setStatus(item, PlanItemStatus.doing);
      case _ItemCommand.complete:
        await setStatus(item, PlanItemStatus.done);
      case _ItemCommand.defer:
        await setStatus(item, PlanItemStatus.deferred);
      case _ItemCommand.restore:
        await setStatus(item, PlanItemStatus.todo);
      case _ItemCommand.focus:
        await showFocusTimerSheet(context);
      case _ItemCommand.edit:
        await editItem(item);
      case _ItemCommand.delete:
        await deleteItem(item);
    }
  }
}

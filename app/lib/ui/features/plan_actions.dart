import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart' show monthDay;
import '../shared/failure_feedback.dart';
import '../design/haptics.dart';
import 'plan_dialogs.dart';
import '../shared/undo_feedback.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';

/// 从待办打开学习页；页面把导航入口传进来，动作层不依赖 navigation.dart，
/// 也就不会经由导航模块反向依赖页面。
typedef PlanOpenStudy = Future<void> Function(
  BuildContext context,
  PlanItem item,
);

/// 待办面板选中的命令：跳转与改状态各一条，不再用字符串约定动作。
enum _ItemCommand { study, redo, capture, complete, restore, edit, delete }

/// 对话首屏待办区块的写入动作：新增、改标题与开始时间、勾选完成与删除。
///
/// schema 42 起 `plan_item` 只保留题目关联、标题、两态状态与可选开始日期
/// （ADR-0154 决定 3），归属、说明与截止日期不再存在；首屏只负责排列界面，
/// 对话框、服务调用与撤销回执都走这里。
class TodoActions {
  const TodoActions({required this.context});

  /// 页面传进来的上下文；每次重建都换一份，对话框与提示都从这里取主题。
  final BuildContext context;

  /// 新建一条待办；可以关联一道题目，也可以只写标题。
  static Future<void> add(
    BuildContext context, {
    String? questionId,
    String? suggestedTitle,
  }) async {
    try {
      final plan = AppScope.of(context).study.plan;
      final draft = await showZhixinDialog<ItemDraft>(
        context: context,
        builder: (_) => ItemDialog(suggestedTitle: suggestedTitle),
      );
      if (draft == null || !context.mounted) return;
      await plan.addItem(
        questionId: questionId,
        title: draft.title,
        startAt: draft.startAt,
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '保存待办',
        kind: 'plan_item_save',
        kept: '待办没有创建',
      );
    }
  }

  /// 修改一条待办的名称与开始时间。
  Future<void> edit(PlanItem item) async {
    final draft = await showZhixinDialog<ItemDraft>(
      context: context,
      builder: (_) => ItemDialog(initial: item),
    );
    if (draft == null || !context.mounted) return;
    try {
      final result = await AppScope.of(context).study.plan
          .updateItem(id: item.id, title: draft.title, startAt: draft.startAt);
      if (!context.mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) return;
      showActionToast(
        context,
        '已修改待办',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '修改待办',
        kind: 'plan_item_update',
        kept: '待办保持原来的内容',
      );
    }
  }

  /// 删除一条待办；关联题目与作答保留，提示条提供撤销。
  Future<void> delete(PlanItem item) async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除「${item.title}」',
      content: const Text('删除后这条待办从首屏消失，题目与作答保留。可以在提示条里撤销。'),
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
        '已删除待办',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '删除待办',
        kind: 'plan_item_delete',
        kept: '待办还在',
      );
    }
  }

  /// 勾选完成首屏的一行人工待办；写入之后的数据由订阅带回。
  Future<void> complete(PlanItem item) => setStatus(item, PlanItemStatus.done);

  /// 修改待办状态；提示条给出撤销。
  Future<void> setStatus(PlanItem item, PlanItemStatus status) async {
    try {
      final result = await AppScope.of(context).study.plan
          .setStatus(item.id, status);
      if (status == PlanItemStatus.done) {
        ZhixinHaptics.medium();
      }
      if (!context.mounted) return;
      if (!result.changed) {
        final reason = result.skippedReason;
        if (reason != null && reason.isNotEmpty) showToast(context, reason);
        return;
      }
      final receiptId = result.receiptId;
      final message = _statusMessage(status);
      if (receiptId == null) {
        showToast(context, message);
        return;
      }
      showActionToast(
        context,
        message,
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '修改待办状态',
        kind: 'plan_item_status',
        kept: '待办状态没有改动',
      );
    }
  }

  String _statusMessage(PlanItemStatus status) => switch (status) {
    PlanItemStatus.done => '已完成待办',
    PlanItemStatus.todo => '已恢复为待办',
    PlanItemStatus.unknown => '已更新待办状态',
  };

  /// 长按首屏的一行待办：就地打开编辑、完成与删除。
  Future<void> openSheet(PlanItem item) async {
    AppScope.maybeOf(context)?.recordTelemetryFeature('todo');
    final action = await showZhixinSheet<_ItemCommand>(
      context: context,
      builder: (sheetContext) {
        final theme = sheetContext.zhixin;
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
                    item.status.label,
                    tone: item.open ? TagTone.accent : TagTone.muted,
                  ),
                ],
              ),
              SizedBox(height: theme.space.sm),
              Text(item.title, style: theme.text.headlineSmall),
              if (item.startAt case final startAt?)
                Padding(
                  padding: EdgeInsets.only(top: theme.space.sm),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        FLucideIcons.calendar,
                        size: 16,
                        color: theme.colors.onSurfaceVariant,
                      ),
                      SizedBox(width: theme.space.sm),
                      Expanded(
                        child: Text(
                          '开始于 ${monthDay(startAt)}',
                          style: theme.text.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              SizedBox(height: theme.space.page),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (item.open)
                    forui.FButton(
                      variant: forui.FButtonVariant.ghost,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () =>
                          Navigator.pop(sheetContext, _ItemCommand.complete),
                      prefix: const Icon(FLucideIcons.check),
                      child: const Text('完成待办'),
                    )
                  else
                    forui.FButton(
                      variant: forui.FButtonVariant.ghost,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () =>
                          Navigator.pop(sheetContext, _ItemCommand.restore),
                      child: const Text('恢复待办'),
                    ),
                  forui.FButton(
                    variant: forui.FButtonVariant.outline,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () =>
                        Navigator.pop(sheetContext, _ItemCommand.edit),
                    child: const Text('编辑待办'),
                  ),
                  forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () =>
                        Navigator.pop(sheetContext, _ItemCommand.delete),
                    child: const Text('删除待办'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case _ItemCommand.complete:
        await complete(item);
      case _ItemCommand.restore:
        await setStatus(item, PlanItemStatus.todo);
      case _ItemCommand.edit:
        await edit(item);
      case _ItemCommand.delete:
        await delete(item);
      case _ItemCommand.study || _ItemCommand.redo || _ItemCommand.capture:
        break;
    }
  }
}

/// 从讨论卡与桌面小组件打开一条待办：首屏不做独立详情页，读到关联题目就进
/// 题目页，否则打开待办操作面板。
class PlanActions {
  PlanActions({
    required this.context,
    required this.openStudy,
    required this.redo,
    required this.captureForItem,
  });

  /// 页面传进来的上下文；每次重建都换一份，对话框与提示都从这里取主题。
  final BuildContext context;

  /// 打开学习页、重做或录题；导航入口由页面注入。
  final PlanOpenStudy openStudy;
  final PlanOpenStudy redo;
  final PlanOpenStudy captureForItem;

  /// 新建一条待办；旧调用点的写法保留，实现走 [TodoActions.add]。
  static Future<void> createItem(
    BuildContext context, {
    String? questionId,
    String? suggestedTitle,
  }) => TodoActions.add(
    context,
    questionId: questionId,
    suggestedTitle: suggestedTitle,
  );

  /// 打开一条待办的操作面板，按用户选择跳转或改状态。
  Future<void> openItem(PlanItem item) async {
    final todo = TodoActions(context: context);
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
          if (item.open && item.questionId == null)
            forui.FButton(
              onPress: () => Navigator.pop(sheetContext, _ItemCommand.capture),
              prefix: const Icon(FLucideIcons.imagePlus),
              child: const Text('贴一道题'),
            ),
        ];
        final status = <Widget>[
          if (item.open)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: () => Navigator.pop(sheetContext, _ItemCommand.complete),
              prefix: const Icon(FLucideIcons.check),
              child: const Text('完成待办'),
            ),
          if (!item.open)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: () => Navigator.pop(sheetContext, _ItemCommand.restore),
              child: const Text('恢复待办'),
            ),
        ];
        final maintenance = <Widget>[
          forui.FButton(
            variant: forui.FButtonVariant.outline,
            mainAxisSize: MainAxisSize.min,
            onPress: () => Navigator.pop(sheetContext, _ItemCommand.edit),
            child: const Text('编辑待办'),
          ),
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: () => Navigator.pop(sheetContext, _ItemCommand.delete),
            child: const Text('删除待办'),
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
                    item.status.label,
                    tone: item.open ? TagTone.accent : TagTone.muted,
                  ),
                ],
              ),
              SizedBox(height: theme.space.sm),
              Text(item.title, style: theme.text.headlineSmall),
              if (item.startAt case final startAt?)
                fact(FLucideIcons.calendar, '开始于 ${monthDay(startAt)}'),
              SizedBox(height: theme.space.page),
              if (item.questionId != null) ...[
                forui.FButton(
                  onPress: () =>
                      Navigator.pop(sheetContext, _ItemCommand.study),
                  prefix: const Icon(FLucideIcons.play),
                  child: const Text('回到原题'),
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
      case _ItemCommand.complete:
        await todo.complete(item);
      case _ItemCommand.restore:
        await todo.setStatus(item, PlanItemStatus.todo);
      case _ItemCommand.edit:
        await todo.edit(item);
      case _ItemCommand.delete:
        await todo.delete(item);
    }
  }
}

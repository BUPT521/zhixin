import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/question.dart';
import '../../domain/models/study.dart';
import '../../domain/models/write_result.dart';
import '../shared/failure_feedback.dart';
import '../shared/goal_picker.dart';
import '../shared/undo_feedback.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_toast.dart';

/// 记录页与记录查找页共用的写入动作：改归属与清空。
///
/// 两个页面原先各写一份对话框、服务调用与失败说明，同一条记录在两处能做的事
/// 与提示文案不完全一样。动作放在这里之后，页面只把记录编号与显示名称传进来，
/// 写入成功之后按 [onChanged] 通知调用方重读自己的一份数据。
class RecordActions {
  const RecordActions({
    required this.context,
    required this.goals,
    this.onChanged,
  });

  /// 页面传进来的上下文；对话框与提示都从这里取主题。
  final BuildContext context;

  /// 改归属时列出的标签。
  final List<Tag> goals;

  /// 写入成功之后的回调；记录页由订阅带回重读，查找页据此按当前条件重查。
  final VoidCallback? onChanged;

  /// 改标签：先读这条记录当前的标签，再让用户多选，保存之后通知调用方。
  ///
  /// 读取与保存的失败都只给一句可行动的说明，异常本身写进本机诊断记录。
  Future<void> changeGoal(String conversationId) async {
    final scope = AppScope.of(context);
    final ConversationRecord? record;
    try {
      record = await scope.chat.discussion.byId(conversationId);
    } catch (error, stack) {
      if (!context.mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '读取讨论标签',
          kind: 'records_goal_read',
          next: retryAgain,
        ),
      );
      return;
    }
    if (!context.mounted || record == null) return;
    final picked = await showTagPickerFor(
      context,
      selected: record.tags,
      title: '这条讨论的标签',
    );
    if (picked == null || !context.mounted) return;
    final before = {for (final tag in record.tags) tag.id};
    final after = {for (final tag in picked) tag.id};
    if (before.length == after.length && before.containsAll(after)) return;
    final WriteResult result;
    try {
      result = await scope.chat.discussion.setTags(conversationId, picked);
    } catch (error, stack) {
      if (!context.mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '更改讨论标签',
          kind: 'records_goal',
          next: retryReselect,
        ),
      );
      return;
    }
    if (!context.mounted) return;
    if (!result.changed) {
      showToast(context, result.skippedReason ?? '标签没有变化');
      onChanged?.call();
      return;
    }
    _showResult('已更新讨论标签', result.receiptId);
  }

  /// 改一道题的标签：题干、作答与复习安排保留，多选写入并留撤销回执。
  Future<void> changeQuestionTags(Question question) async {
    final picked = await showTagPickerFor(
      context,
      selected: question.tags,
      title: '这道题的标签',
    );
    if (picked == null || !context.mounted) return;
    final before = {for (final tag in question.tags) tag.id};
    final after = {for (final tag in picked) tag.id};
    if (before.length == after.length && before.containsAll(after)) return;
    try {
      final result = await AppScope.of(context).chat.learning
          .setQuestionTagList(question.id, picked);
      if (!context.mounted) return;
      _showResult(result.skippedReason ?? '已更新题目标签', result.receiptId);
    } catch (error, stack) {
      if (!context.mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '修改这道题的标签',
        kind: 'question_move_goal',
      );
    }
  }

  /// 清空一条学习记录；消息与作答一起删除，确认之后才写。
  ///
  /// 返回真表示已经清空，调用方若按一次性的结果列表显示（查找页），据此重查。
  Future<bool> clear({
    required String conversationId,
    required String title,
  }) async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '清空这条记录',
      content: const Text('将移入回收站保留 14 天，可在“我的 → 回收站”还原。'),
      confirmLabel: '清空',
      destructive: true,
    );
    if (!confirmed || !context.mounted) return false;
    final WriteResult result;
    try {
      result = await AppScope.of(context).chat.discussion.clear(conversationId);
    } catch (error, stack) {
      if (!context.mounted) return false;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '清空这条记录',
          kind: 'records_clear',
        ),
      );
      return false;
    }
    if (!context.mounted) return false;
    _showResult('已清空这条记录', result.receiptId);
    return true;
  }

  void _showResult(String message, String? receiptId) {
    if (receiptId == null) {
      showToast(context, message);
    } else {
      showUndoToast(context, message, receiptId, onUndone: onChanged);
    }
    onChanged?.call();
  }
}

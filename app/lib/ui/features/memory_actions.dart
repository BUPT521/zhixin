import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/memory_service.dart' show MemoryEditConflict;
import '../../application/memory_view.dart' show MemoryItemView;
import '../../domain/models/memory.dart';
import '../../domain/models/write_result.dart';
import '../shared/failure_feedback.dart';
import 'memory_dialog.dart';
import '../design/theme.dart';
import '../shared/undo_feedback.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_list_actions.dart';
import '../shared/search_result_widgets.dart';
import '../design/zhixin_toast.dart';

/// 记忆页与记忆查找页共用的写入入口：新增、修改、恢复、删除与撤销回执。
///
/// 两个页面都按同一套提交与撤销规则写入，弹窗、确认框与提示条只在这里排一次，
/// 避免查找页另写一份之后提示文字或撤销行为分叉。函数返回是否真的写入，页面
/// 据此决定要不要重新读取自己的结果。

/// 记忆写入成功后再关闭弹窗，查找页按回执刷新。
Future<bool> addMemory(
  BuildContext context, {
  Future<void> Function()? reload,
}) => _saveMemory(context, reload: reload);

/// 讨论和求助共用记忆编辑框。取消不会处理原卡片，确认后仍走提案核对。
Future<void> editMemorySuggestion(
  BuildContext context,
  String conversationId,
  MemoryItemView item, {
  Memory? mergeTarget,
}) async {
  final messageId = item.messageId;
  if (messageId == null) return;
  final discussion = AppScope.of(context).chat.discussion;
  final result = await showZhixinDialog<MemoryDialogResult>(
    context: context,
    builder: (_) => MemoryDialog(
      suggestion: item.draft,
      memory: mergeTarget,
      onSave: (target, draft) async {
        final accepted = await discussion.acceptMemoryItem(
          conversationId: conversationId,
          messageId: messageId,
          proposal: item.draft,
          edited: draft,
          mergeTarget: target,
        );
        final change = accepted.change;
        return change == null
            ? WriteResult.skipped(accepted.notice)
            : WriteResult.applied(receiptId: change.receiptId);
      },
    ),
  );
  final write = result?.writeResult;
  if (write == null || !context.mounted) return;
  showToast(context, write.skippedReason ?? '已记下这条记忆');
}

Future<bool> editMemory(
  BuildContext context,
  Memory memory, {
  Future<void> Function()? reload,
}) => _saveMemory(context, memory: memory, reload: reload);

Future<bool> _saveMemory(
  BuildContext context, {
  Memory? memory,
  Future<void> Function()? reload,
}) async {
  final service = AppScope.of(context).memory.edit;
  final result = await showZhixinDialog<MemoryDialogResult>(
    context: context,
    builder: (_) => MemoryDialog(
      memory: memory,
      onSave: (current, draft) => current == null
          ? service.add(
              content: draft.content,
              isPinned: draft.isPinned,
              validUntil: draft.validUntil,
            )
          : service.save(
              current,
              content: draft.content,
              isPinned: draft.isPinned,
              validUntil: draft.validUntil,
            ),
    ),
  );
  if (result == null || !context.mounted) return false;
  final edit = result.edit;
  if (edit != null) return editMemory(context, edit, reload: reload);
  final writeResult = result.writeResult!;
  if (!writeResult.changed) {
    showToast(context, writeResult.skippedReason ?? '这条记忆没有变化');
    await reload?.call();
    return false;
  }
  showMemoryReceipt(
    context,
    memory == null ? '已记下这条记忆' : '已修改这条记忆',
    writeResult.receiptId,
    reload: reload,
  );
  return true;
}

/// 过期或已删除条目恢复：已删除条目直接恢复，已过期条目选新的有效期。
Future<bool> restoreMemory(
  BuildContext context,
  Memory memory, {
  Future<void> Function()? reload,
}) async {
  if (memory.deleted) {
    try {
      final writeResult = await AppScope.of(context).memory.edit
          .restore(memory.id);
      if (!context.mounted) return false;
      if (!writeResult.changed) {
        // 其他操作已恢复或清理了该条目，当前查找结果仍保留旧行。
        showToast(context, writeResult.skippedReason ?? '这条记忆已恢复或已被清理');
        await reload?.call();
        return false;
      }
      showMemoryReceipt(
        context,
        '已恢复这条记忆',
        writeResult.receiptId,
        reload: reload,
      );
      return true;
    } catch (error, stack) {
      if (!context.mounted) return false;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '恢复这条记忆',
          kind: 'memory_restore',
          next: retryNext,
        ),
      );
      return false;
    }
  }
  final policy = AppScope.of(context).timePolicy;
  final picked = await pickMemoryExpiry(context);
  if (picked == null || !context.mounted) return false;
  final problem = memoryValidUntilProblem(picked, policy.now);
  if (problem != null) {
    showToast(context, problem);
    return false;
  }
  try {
    final writeResult = await AppScope.of(context).memory.edit
        .save(memory, content: memory.content, validUntil: picked);
    if (!context.mounted) return false;
    if (!writeResult.changed) {
      showToast(context, writeResult.skippedReason ?? '这条记忆没有变化');
      await reload?.call();
      return false;
    }
    showMemoryReceipt(
      context,
      '已恢复这条记忆',
      writeResult.receiptId,
      reload: reload,
    );
    return true;
  } on MemoryEditConflict {
    if (!context.mounted) return false;
    showToast(context, '有效期已在别处修改，请核对后再延长。');
    await reload?.call();
    return false;
  } catch (error, stack) {
    if (!context.mounted) return false;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '恢复这条记忆',
        kind: 'memory_restore',
        next: retryNext,
      ),
    );
    return false;
  }
}

/// 删除一条记忆：先说明影响，确认之后软删除并给出撤销。
Future<bool> deleteMemory(
  BuildContext context,
  Memory memory, {
  Future<void> Function()? reload,
}) async {
  final confirmed = await confirmZhixin(
    context: context,
    title: '删除这条记忆',
    content: Text('${memoryDeleteImpact(memory)}“${memory.content}”'),
    confirmLabel: '删除',
    destructive: true,
  );
  if (!confirmed || !context.mounted) return false;
  try {
    final result = await AppScope.of(context).memory.edit.delete(memory);
    if (!context.mounted) return false;
    if (!result.changed) {
      showToast(context, result.skippedReason ?? '这条记忆已不存在');
      await reload?.call();
      return false;
    }
    showMemoryReceipt(context, '已删除这条记忆', result.receiptId, reload: reload);
    return true;
  } catch (error, stack) {
    if (!context.mounted) return false;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '删除这条记忆',
        kind: 'memory_delete',
        next: retryNext,
      ),
    );
    return false;
  }
}

/// 删除前说明会影响哪些建议。
String memoryDeleteImpact(Memory memory) => '删除后，后续对话不再参考这条记忆。';

/// 保存、删除与恢复的提示条指向各自撤销回执；撤销按反向规则写回。
void showMemoryReceipt(
  BuildContext context,
  String message,
  String? receiptId, {
  Future<void> Function()? reload,
}) {
  if (receiptId == null || receiptId.isEmpty) {
    showToast(context, message);
    return;
  }
  showUndoToast(context, message, receiptId, reload: reload);
}

/// 记忆页和查找结果共用来源入口，点正文仍可编辑。
Widget memoryRow(
  BuildContext context,
  Memory memory, {
  Widget? searchTitle,
  Widget? sourceLine,
  Future<void> Function()? reload,
}) {
  final theme = context.zhixin;
  final expired =
      memory.active && !memory.isValidAt(AppScope.of(context).timePolicy.now);
  // 写入成功之后重读一次自己的结果；撤销也从提示条走同一次重读。
  Future<void> run(Future<bool> Function() action) async {
    final changed = await action();
    if (!changed || !context.mounted) return;
    await reload?.call();
  }

  void restore() => run(() => restoreMemory(context, memory, reload: reload));
  void edit() => run(() => editMemory(context, memory, reload: reload));
  void remove() => run(() => deleteMemory(context, memory, reload: reload));
  final canRestore = memory.deleted || expired;
  // 记忆页已有分组标题。查找结果不分组，才需要逐条标明状态。
  final details = <Widget>[
    if (searchTitle != null && (memory.isPinned || memory.deleted || expired))
      TagRow(
        children: [
          if (memory.isPinned)
            const StatusTag('置顶', tone: TagTone.accent, animated: false),
          if (memory.deleted)
            const StatusTag('已删除', tone: TagTone.muted, animated: false)
          else if (expired)
            const StatusTag('已过期', tone: TagTone.muted, animated: false),
        ],
      ),
    ?sourceLine,
    if (memory.validUntil != null)
      Text(
        memory.validLabel,
        style: theme.text.bodySmall.copyWith(
          color: theme.colors.onSurfaceVariant,
        ),
      ),
  ];
  final subtitle = details.isEmpty
      ? null
      : Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: theme.space.xs,
          children: details,
        );
  const more = ZhixinRowMenuButton(label: '更多记忆操作');
  final open = memory.deleted ? restore : edit;
  return ZhixinInteractiveRow(
    rowKey: ValueKey(
      searchTitle == null
          ? 'memory-row-${memory.id}'
          : 'memory-search-row-${memory.id}',
    ),
    previewTitle: memory.content,
    previewSubtitle: memory.validLabel,
    clipRadius: BorderRadius.zero,
    leadingSwipe: expired
        ? ZhixinSwipeAction(
            label: '延长有效期',
            icon: FLucideIcons.rotateCcw,
            onTriggered: restore,
          )
        : null,
    contextActions: [
      if (canRestore)
        ZhixinContextAction(
          label: memory.deleted ? '恢复' : '延长有效期',
          icon: FLucideIcons.rotateCcw,
          onSelected: restore,
        ),
      if (!memory.deleted)
        ZhixinContextAction(
          label: '修改',
          icon: FLucideIcons.pencil,
          onSelected: edit,
        ),
      if (!memory.deleted)
        ZhixinContextAction(
          label: '删除',
          icon: FLucideIcons.trash2,
          destructive: true,
          onSelected: remove,
        ),
    ],
    child: searchTitle == null
        ? GroupRow(
            icon: FLucideIcons.brain,
            title: memory.content,
            subtitleWidget: subtitle,
            suffix: more,
            onPress: open,
          )
        : SearchResultRow(
            title: searchTitle,
            subtitle: subtitle,
            trailing: more,
            onTap: open,
          ),
  );
}

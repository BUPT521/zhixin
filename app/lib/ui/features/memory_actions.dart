import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/memory_service.dart';
import '../../domain/models/memory.dart';
import '../design/date_time_dialogs.dart';
import '../shared/failure_feedback.dart';
import 'memory_dialog.dart';
import '../design/theme.dart';
import '../shared/undo_feedback.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_menu.dart';
import '../design/zhixin_toast.dart';

/// 记忆页与记忆查找页共用的写入入口：新增、修改、恢复、删除与撤销回执。
///
/// 两个页面都按同一套提交与撤销规则写入，弹窗、确认框与提示条只在这里排一次，
/// 避免查找页另写一份之后提示文字或撤销行为分叉。函数返回是否真的写入，页面
/// 据此决定要不要重新读取自己的结果。

/// 记一条新记忆；保存成功之后提示条带“撤销”。
Future<bool> addMemory(
  BuildContext context, {
  Future<void> Function()? reload,
}) async {
  final result = await showZhixinDialog<MemoryDialogResult>(
    context: context,
    builder: (_) => const MemoryDialog(),
  );
  if (result == null || !context.mounted) return false;
  // 用户在弹窗里选了“改这条”：转到那条记忆的编辑框，不再新增。
  final edit = result.edit;
  if (edit != null) return editMemory(context, edit, reload: reload);
  final draft = result.draft;
  if (draft == null) return false;
  try {
    final writeResult = await AppScope.of(context).memory.edit.add(
      content: draft.content,
      isPinned: draft.isPinned,
      validUntil: draft.validUntil,
      goalId: draft.goalId,
      materialId: draft.materialId,
    );
    if (!context.mounted || !writeResult.changed) return false;
    showMemoryReceipt(
      context,
      '已记下这条记忆',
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
        action: '保存这条记忆',
        kind: 'memory_add',
        kept: '记忆没有写入',
        next: retryNext,
      ),
    );
    return false;
  }
}

/// 修改一条记忆；内容与类型没有变化时只提示没有变化，不形成提交。
Future<bool> editMemory(
  BuildContext context,
  Memory memory, {
  Future<void> Function()? reload,
}) async {
  final result = await showZhixinDialog<MemoryDialogResult>(
    context: context,
    builder: (_) => MemoryDialog(memory: memory),
  );
  final draft = result?.draft;
  if (draft == null || !context.mounted) return false;
  try {
    final writeResult = await AppScope.of(context).memory.edit.save(
      memory,
      content: draft.content,
      isPinned: draft.isPinned,
      validUntil: draft.validUntil,
    );
    if (!context.mounted) return false;
    if (!writeResult.changed) {
      showToast(context, writeResult.skippedReason ?? '这条记忆没有变化');
      return false;
    }
    showMemoryReceipt(
      context,
      '已修改这条记忆',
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
        action: '修改这条记忆',
        kind: 'memory_edit',
        kept: '记忆仍是修改前的内容',
        next: retryNext,
      ),
    );
    return false;
  }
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
        showToast(context, writeResult.skippedReason ?? '这条记忆没有变化');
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
          kept: '这条记忆仍是已删除状态',
          next: retryNext,
        ),
      );
      return false;
    }
  }
  final now = AppScope.of(context).timePolicy.now;
  final picked = await showZhixinDatePicker(
    context: context,
    initialDate: now,
    firstDate: now,
    lastDate: DateTime(now.year + 10, now.month, now.day),
  );
  if (picked == null || !context.mounted) return false;
  try {
    final writeResult = await AppScope.of(context).memory.edit
        .save(memory, content: memory.content, validUntil: picked);
    if (!context.mounted) return false;
    if (!writeResult.changed) {
      showToast(context, writeResult.skippedReason ?? '这条记忆没有变化');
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
        kept: '这条记忆仍是过期的状态',
        next: retryNext,
      ),
    );
    return false;
  }
}

/// 删除一条记忆：先说明会影响哪些建议，确认之后软删除并给出撤销。
Future<bool> deleteMemory(
  BuildContext context,
  Memory memory,
  Map<String, String> scopeLabels, {
  Future<void> Function()? reload,
}) async {
  final confirmed = await confirmZhixin(
    context: context,
    title: '删除这条记忆',
    content: Text(
      '${memoryDeleteImpact(memory, scopeLabels)}“${memory.content}”',
    ),
    confirmLabel: '删除',
    destructive: true,
  );
  if (!confirmed || !context.mounted) return false;
  try {
    final result = await AppScope.of(context).memory.edit.delete(memory.id);
    if (!context.mounted || !result.changed) return false;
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
        kept: '这条记忆还在',
        next: retryNext,
      ),
    );
    return false;
  }
}

/// 删除前说明会影响哪些建议：按类型说清不再被参考的内容，按范围说清影响面。
String memoryDeleteImpact(Memory memory, Map<String, String> scopeLabels) {
  final scope = memoryScopeOf(scopeLabels, memory);
  final place = scope == null ? '全部学习里' : '「$scope」下';
  return '删除后，$place不再参考这条记忆。';
}

/// 目标或材料被删除之后范围名字的写法：记忆页、记忆查找页共用这一处。
const String memoryScopeDeleted = '范围已删除';

/// 范围标识换成显示名；不限定范围时返回空，由调用方决定要不要显示这一行。
String? memoryScopeOf(Map<String, String>? scopeLabels, Memory memory) =>
    MemoryPageView(
      memories: const [],
      scopeLabels: scopeLabels ?? const {},
    ).labelFor(memory);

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
  showActionToast(
    context,
    message,
    label: '撤销',
    onPressed: () => undoCommitWithFeedback(context, receiptId, reload: reload),
  );
}

/// 一条记忆：左滑恢复或修改，右滑删除，长按预览与行尾菜单给出同样三条动作。
///
/// 记忆页与记忆查找页原先各写一份同样的行，动作、确认框与提示条都在上面这一组
/// 函数里，只有外观上的两处差别留在这里：查找页多出状态标签与来源详情
/// （[withSourceDetail]），标题可以换成命中位置附近的一段（[title]）。
///
/// 写入之后要不要重读由 [reload] 给出：记忆页的内容由订阅带回，查找页按当前
/// 条件重查一次，撤销也走这一份重读。
Widget memoryRow(
  BuildContext context,
  Memory memory,
  Map<String, String> scopeLabels, {
  required bool withSourceDetail,
  String? title,
  Future<void> Function()? reload,
}) {
  final theme = context.zhixin;
  final now = AppScope.of(context).timePolicy.now;
  final expired = memory.active && !memory.isValidAt(now);
  final scope = memoryScopeOf(scopeLabels, memory);
  final label = title ?? memory.content;
  // 写入成功之后重读一次自己的结果；撤销也从提示条走同一次重读。
  Future<void> run(Future<bool> Function() action) async {
    final changed = await action();
    if (!changed || !context.mounted) return;
    await reload?.call();
  }

  void restore() => run(() => restoreMemory(context, memory, reload: reload));
  void edit() => run(() => editMemory(context, memory, reload: reload));
  void remove() =>
      run(() => deleteMemory(context, memory, scopeLabels, reload: reload));
  final canRestore = memory.deleted || expired;
  final sourceTag = StatusTag(
    memory.sourceLabel,
    tone: memory.sourceKind == MemorySourceKind.user
        ? TagTone.neutral
        : TagTone.attention,
  );
  return ZhixinInteractiveRow(
    rowKey: ValueKey(
      withSourceDetail
          ? 'memory-search-row-${memory.id}'
          : 'memory-row-${memory.id}',
    ),
    previewTitle: label,
    previewSubtitle: ['有效期：${memory.validLabel}', ?scope].join(' · '),
    clipRadius: BorderRadius.zero,
    leadingSwipe: ZhixinSwipeAction(
      label: canRestore ? '恢复' : '修改',
      icon: canRestore ? FLucideIcons.rotateCcw : FLucideIcons.pencil,
      onTriggered: canRestore ? restore : edit,
    ),
    trailingSwipe: memory.deleted
        ? null
        : ZhixinSwipeAction(
            label: '删除',
            icon: FLucideIcons.trash2,
            destructive: true,
            onTriggered: remove,
          ),
    contextActions: [
      if (canRestore)
        ZhixinContextAction(
          label: memory.deleted ? '恢复记忆' : '恢复（延长有效期）',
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
    child: GroupRow(
      icon: FLucideIcons.brain,
      title: label,
      titleWidget: withSourceDetail
          ? Text(label, maxLines: 3, overflow: TextOverflow.ellipsis)
          : null,
      subtitleWidget: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TagRow(
            children: [
              if (memory.isPinned)
                const StatusTag('置顶', tone: TagTone.accent, animated: false),
              sourceTag,
              if (memory.deleted)
                const StatusTag('已删除', tone: TagTone.muted, animated: false)
              else if (expired)
                const StatusTag('已过期', tone: TagTone.muted, animated: false),
            ],
          ),
          SizedBox(height: theme.space.xs),
          Text(
            ['有效期：${memory.validLabel}', ?scope].join(' · '),
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
      suffix: moreMenu(
        items: [
          if (canRestore)
            ZhixinMenuItem(
              label: memory.deleted ? '恢复记忆' : '恢复（延长有效期）',
              onSelected: restore,
            ),
          if (!memory.deleted) ...[
            ZhixinMenuItem(label: '修改', onSelected: edit),
            ZhixinMenuItem(label: '删除', onSelected: remove),
          ],
        ],
      ),
      onPress: null,
      mutedWhenDisabled: false,
    ),
  );
}

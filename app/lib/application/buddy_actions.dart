import 'dart:convert';

import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/memory_repository.dart';
import '../domain/models/memory.dart';
import '../domain/models/memory_draft.dart';
import '../domain/rules/content_identity.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/time_policy.dart';
import '../domain/rules/uuid_v7.dart';
import 'memory_view.dart';

/// 一次写入的结果：给界面显示回执，并拿到可以撤销的回执编号（`action_receipt.id`）。
class AppliedChange {
  const AppliedChange({
    required this.receiptId,
    required this.text,
    this.draft,
    this.memoryId,
  });

  final String receiptId;
  final String text;
  final MemoryDraft? draft;
  final String? memoryId;
}

/// 一条记忆没有写入的原因。
enum MemorySkipReason { tooLong, missingTarget, noChange }

/// 一条被跳过的记忆：哪条草案、为什么没有写入。
class MemorySkip {
  const MemorySkip({
    required this.reason,
    required this.draft,
    required this.message,
  });

  final MemorySkipReason reason;
  final MemoryDraft draft;
  final String message;

  bool get keepsCard => reason == MemorySkipReason.tooLong;
}

class ApplyResult {
  const ApplyResult({this.changes = const [], this.skipped = const []});

  final List<AppliedChange> changes;
  final List<MemorySkip> skipped;

  bool get isEmpty => changes.isEmpty;
}

/// 把本轮模型给出的记忆改动整理成卡片：内容为空的不出现，超长的照常保留卡片。
({List<MemoryDraft> cards, List<MemorySkip> skipped}) memoryCards(
  Iterable<MemoryDraft> drafts,
) {
  final cards = <MemoryDraft>[];
  final skipped = <MemorySkip>[];
  var index = 0;
  for (final draft in uniqueById(drafts, (draft) => draft.contentId)) {
    final content = draft.content.trim();
    if (content.isEmpty && draft.action != MemoryCardAction.delete) continue;
    final card = MemoryDraft(
      id: 'm${index++}',
      goalId: draft.goalId,
      materialId: draft.materialId,
      isPinned: draft.isPinned,
      content: content,
      validUntil: draft.validUntil,
      source: draft.source,
      action: draft.action,
      targetId: draft.targetId,
      previousContent: draft.previousContent?.trim(),
      previous: draft.previous,
    );
    if (card.tooLong) {
      skipped.add(
        MemorySkip(
          reason: MemorySkipReason.tooLong,
          draft: card,
          message: '记忆内容超过 $memoryContentLimit 字，未保存。',
        ),
      );
    }
    cards.add(card);
  }
  return (cards: cards, skipped: skipped);
}

/// 把记忆改动写进库并登记撤销回执。
Future<ApplyResult> applyMemoryDrafts({
  required WriteTransactions transactions,
  required MemoryRepository memories,
  required ActionReceiptRepository receipts,
  required List<MemoryDraft> drafts,
  required MemorySourceKind sourceKind,
  String? sourceId,
  String? goalId,
  String? materialId,
  String? conversationId,
  WriteTransaction? transaction,
  Clock clock = systemClock,
}) async {
  final changes = <AppliedChange>[];
  final skipped = <MemorySkip>[];
  if (drafts.isEmpty) return const ApplyResult();
  final now = clock();

  Future<ApplyResult> apply(WriteTransaction txn) async {
    final existing = await memories.list();
    final keys = <String>{
      for (final memory in existing)
        if (memory.isValidAt(now))
          _memoryKey(
            goalId: memory.goalId,
            materialId: memory.materialId,
            content: memory.content,
          ),
    };
    final touched = <String>{};

    for (final draft in drafts) {
      final content = draft.content.trim();
      if (content.isEmpty && draft.action != MemoryCardAction.delete) continue;
      if (draft.tooLong) {
        skipped.add(
          MemorySkip(
            reason: MemorySkipReason.tooLong,
            draft: draft,
            message: '记忆内容超过 $memoryContentLimit 字，未保存。',
          ),
        );
        continue;
      }

      switch (draft.action) {
        case MemoryCardAction.add:
          final nextGoalId = draft.isPinned ? null : (draft.goalId ?? goalId);
          final nextMaterialId = draft.isPinned
              ? null
              : (draft.materialId ?? materialId);
          final key = _memoryKey(
            goalId: nextGoalId,
            materialId: nextMaterialId,
            content: content,
          );
          if (!keys.add(key)) continue;

          final memoryId = newUuidV7();
          await memories.create(
            id: memoryId,
            goalId: nextGoalId,
            materialId: nextMaterialId,
            content: content,
            isPinned: draft.isPinned,
            sourceKind: sourceKind,
            sourceId: sourceId,
            validUntil: draft.validUntil,
            transaction: txn,
          );
          final summary = '已添加记忆：$content';
          final receiptId = await receipts.create(
            actionKind: 'add_memory',
            summary: summary,
            undoPayloadJson: jsonEncode({
              'op': 'undo_create',
              'table': 'memory',
              'row_id': memoryId,
            }),
            conversationId: conversationId,
            transaction: txn,
          );
          changes.add(
            AppliedChange(
              receiptId: receiptId,
              text: summary,
              draft: draft,
              memoryId: memoryId,
            ),
          );

        case MemoryCardAction.update:
          final targetId = draft.targetId;
          final target = targetId == null
              ? null
              : await memories.byId(targetId, transaction: txn);
          if (target == null ||
              !target.active ||
              !_targetMatchesDraft(draft, target) ||
              !touched.add(target.id)) {
            skipped.add(
              MemorySkip(
                reason: MemorySkipReason.missingTarget,
                draft: draft,
                message: '要修改的这条记忆已经不存在或已经改过，没有保存。',
              ),
            );
            continue;
          }
          // 工具解析时已经补齐省略的字段，false 和 null 是用户要保存的最终值。
          final nextPinned = draft.isPinned;
          // 显式的 null 表示解除归属，不能再用旧值兜底。
          final nextGoalId = nextPinned ? null : draft.goalId;
          final nextMaterialId = nextPinned ? null : draft.materialId;
          if (target.content == content &&
              target.goalId == nextGoalId &&
              target.materialId == nextMaterialId &&
              target.isPinned == nextPinned &&
              _sameValidUntil(target.validUntil, draft.validUntil)) {
            skipped.add(
              MemorySkip(
                reason: MemorySkipReason.noChange,
                draft: draft,
                message: '这条记忆没有变化，没有保存。',
              ),
            );
            continue;
          }
          await memories.updateContent(
            target.id,
            content: content,
            goalId: nextGoalId,
            materialId: nextMaterialId,
            isPinned: nextPinned,
            validUntil: draft.validUntil,
            transaction: txn,
          );
          final summary = '已修改记忆：$content';
          final receiptId = await receipts.create(
            actionKind: 'edit_memory',
            summary: summary,
            undoPayloadJson: jsonEncode({
              'op': 'restore_values',
              'table': 'memory',
              'row_id': target.id,
              'values': {
                'content': target.content,
                'goal_id': target.goalId,
                'material_id': target.materialId,
                'is_pinned': target.isPinned ? 1 : 0,
                'valid_until': target.validUntil == null
                    ? null
                    : formatDateTime(target.validUntil!),
              },
            }),
            conversationId: conversationId,
            transaction: txn,
          );
          changes.add(
            AppliedChange(
              receiptId: receiptId,
              text: summary,
              draft: draft,
              memoryId: target.id,
            ),
          );

        case MemoryCardAction.delete:
          final targetId = draft.targetId;
          final target = targetId == null
              ? null
              : await memories.byId(targetId, transaction: txn);
          if (target == null ||
              !target.active ||
              (draft.previousContent != null &&
                  draft.previousContent!.trim() != target.content.trim()) ||
              !touched.add(target.id)) {
            skipped.add(
              MemorySkip(
                reason: MemorySkipReason.missingTarget,
                draft: draft,
                message: '要删除的这条记忆已经不存在，没有改动。',
              ),
            );
            continue;
          }
          await memories.delete(target.id, transaction: txn);
          final summary = '已删除记忆：${target.content}';
          final receiptId = await receipts.create(
            actionKind: 'delete_memory',
            summary: summary,
            undoPayloadJson: jsonEncode({
              'op': 'soft_delete',
              'table': 'memory',
              'row_id': target.id,
            }),
            conversationId: conversationId,
            transaction: txn,
          );
          changes.add(
            AppliedChange(
              receiptId: receiptId,
              text: summary,
              draft: draft,
              memoryId: target.id,
            ),
          );
      }
    }
    return ApplyResult(changes: changes, skipped: skipped);
  }

  return transaction == null ? transactions.run(apply) : apply(transaction);
}

bool _sameValidUntil(DateTime? left, DateTime? right) {
  if (left == null || right == null) return left == right;
  return left.toUtc() == right.toUtc();
}

/// 建议生成之后目标有没有被改过。
///
/// 新卡片带着完整快照；旧卡片只有正文，按正文核对，保持原来的行为。
bool _targetMatchesDraft(MemoryDraft draft, Memory target) {
  final previous = draft.previous;
  if (previous != null) return previous.matches(target);
  if (draft.previousContent == null) return true;
  return draft.previousContent!.trim() == target.content.trim();
}

String _memoryKey({
  required String? goalId,
  required String? materialId,
  required String content,
}) => '${goalId ?? ''}\u0000${materialId ?? ''}\u0000$content';

/// 确认写入一条记忆提案，再更新来源消息卡片状态与回执编号。
Future<AcceptedMemory> confirmMemoryDraft({
  required WriteTransaction transaction,
  required WriteTransactions transactions,
  required MemoryRepository memories,
  required ActionReceiptRepository receipts,
  required MemoryDraft draft,
  required MemorySourceKind sourceKind,
  required String sourceId,
  String? goalId,
  String? materialId,
  String? conversationId,
  required Clock clock,
  required Future<void> Function(MemoryCardStatus status, String? receiptId)
  recordStatus,
}) async {
  final applied = await applyMemoryDrafts(
    transactions: transactions,
    memories: memories,
    receipts: receipts,
    drafts: [draft],
    sourceKind: sourceKind,
    sourceId: sourceId,
    goalId: goalId,
    materialId: materialId,
    conversationId: conversationId,
    transaction: transaction,
    clock: clock,
  );
  if (applied.isEmpty) {
    final skip = applied.skipped.firstOrNull;
    if (skip != null) {
      if (skip.keepsCard) {
        return AcceptedMemory(applied: false, notice: skip.message, skip: skip);
      }
      await recordStatus(MemoryCardStatus.dismissed, null);
      return AcceptedMemory(applied: false, notice: skip.message, skip: skip);
    }
    await recordStatus(MemoryCardStatus.dismissed, null);
    return const AcceptedMemory(applied: false, notice: '这条记忆已经存在，没有重复保存。');
  }
  final change = applied.changes.first;
  await recordStatus(MemoryCardStatus.accepted, change.receiptId);
  return AcceptedMemory(applied: true, change: change);
}

import 'dart:convert';

import '../data/db/question_undo.dart';
import '../data/db/sql.dart';
import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/conversation_repository.dart';
import '../data/repository/link_repository.dart' as links;
import '../data/repository/material_repository.dart';
import '../domain/rules/time_policy.dart';
import 'user_failure.dart';

/// 一次操作回执撤销的结果。
class UndoResult {
  const UndoResult({required this.receiptId, required this.message});

  final String receiptId;
  final String message;
}

/// 轻量操作回执的一键撤销入口（ADR-0120 第 5 条）。
///
/// 按 `action_receipt` 记录的逆向恢复载荷回写对应表行与待同步队列，并把回执
/// 标为已撤销；过期或已撤销的回执不重复执行。
class UndoService {
  UndoService({
    required this.receipts,
    required this.transactions,
    this.clock = systemClock,
  });

  final ActionReceiptRepository receipts;
  final WriteTransactions transactions;
  final Clock clock;

  Future<UndoResult> undoReceipt(String receiptId) async {
    final receipt = await receipts.byId(receiptId);
    if (receipt == null) {
      throw const UserFailure('这条操作的撤销记录已清理');
    }
    if (receipt.reverted) {
      return UndoResult(receiptId: receiptId, message: '这次操作已经撤销过了');
    }
    if (receipt.isExpiredAt(clock())) {
      throw const UserFailure('超过撤销保留时间，请到对应列表或回收站恢复');
    }

    var message = '已撤销：${receipt.summary}';
    await transactions.run((txn) async {
      // 同一条回执可能被双击或两个入口同时撤销；事务内重新读取最新状态，
      // 已经撤销或已过期的回执不再应用一次载荷。
      final latest = await receipts.byId(receiptId, transaction: txn);
      if (latest == null) {
        throw const UserFailure('这条操作的撤销记录已清理');
      }
      if (latest.reverted) {
        message = '这次操作已经撤销过了';
        return;
      }
      if (latest.isExpiredAt(clock())) {
        throw const UserFailure('超过撤销保留时间，请到对应列表或回收站恢复');
      }
      final decoded = jsonDecode(latest.undoPayloadJson);
      if (decoded is! Map) {
        throw const UserFailure('撤销记录格式无法识别');
      }
      final payload = {
        for (final entry in decoded.entries)
          if (entry.key is String) entry.key as String: entry.value,
      };
      await _applyPayload(txn, payload);
      await receipts.markReverted(receiptId, transaction: txn);
    });

    return UndoResult(receiptId: receiptId, message: message);
  }

  Future<void> _applyPayload(
    WriteTransaction txn,
    Map<String, Object?> payload,
  ) async {
    if (payload['version'] == 2) {
      try {
        final conflicts = await QuestionUndo(txn).restore(payload['changes']);
        if (conflicts.isNotEmpty) {
          throw UserFailure('以下记录已修改或被引用，无法撤销：${conflicts.join('、')}');
        }
      } on FormatException {
        throw const UserFailure('撤销记录格式无法识别');
      }
      return;
    }
    final table = payload['table'] as String?;
    final rowId = payload['row_id'] as String?;
    if (table == null || rowId == null || table.isEmpty || rowId.isEmpty) {
      throw const UserFailure('撤销记录缺少目标定位');
    }
    final op = payload['op'] as String?;
    switch (op) {
      case 'undo_create':
        // 材料下面还有页码：只软删除材料行会让回收站缺少本次删除的页码清单，
        // 恢复时无处找回。材料按整份删除写入清单与页码，恢复与其他删除一致。
        if (table == 'material') {
          await _undoCreatedMaterial(txn, rowId);
        } else {
          await txn.softDeleteValues(table, rowId);
        }
      case 'soft_delete':
        if (table == 'conversation') {
          final deletionId = payload['deletion_id'];
          if (deletionId is! String ||
              !await ConversationRepository.restoreDeleted(
                txn,
                rowId,
                deletionId: deletionId,
              )) {
            throw const UserFailure('本机缺少本次删除的完整讨论记录，无法恢复');
          }
        } else if (table == 'material') {
          final deletionId = payload['deletion_id'];
          if (deletionId is! String ||
              !await MaterialRepository.restoreDeleted(
                txn,
                rowId,
                deletionId: deletionId,
              )) {
            throw const UserFailure('本机缺少本次删除的完整材料页码，无法恢复');
          }
        } else {
          await txn.restoreValues(table, rowId);
        }
      case 'restore_values':
        final rawValues = payload['values'];
        if (rawValues is! Map) {
          throw const UserFailure('撤销记录缺少恢复内容');
        }
        final values = {
          for (final entry in rawValues.entries)
            if (entry.key is String) entry.key as String: entry.value,
        };
        await txn.updateValues(table, rowId, values);
      case 'set_pinned_tag':
        final tagId = payload['tag_id'];
        if (tagId != null && tagId is! String) {
          throw const UserFailure('撤销记录缺少原来的标签');
        }
        await links.setPinned(txn, table, rowId, tagId as String?);
        await txn.updateValues(table, rowId, {'updated_at': txn.stamp});
      case 'set_plan_question':
        final questionId = payload['question_id'];
        if (questionId != null && questionId is! String) {
          throw const UserFailure('撤销记录缺少原来的题目');
        }
        await links.replaceLinks(txn, table, rowId, 'about', {
          if (questionId != null) ('question', questionId as String),
        });
        await txn.updateValues(table, rowId, {'updated_at': txn.stamp});
      default:
        throw const UserFailure('不支持撤销这种操作');
    }
  }

  /// 撤销一次材料的创建：材料与它的页一起软删除，并按同一次删除写恢复清单。
  Future<void> _undoCreatedMaterial(
    WriteTransaction txn,
    String materialId,
  ) async {
    final pages = await txn.executor.selectGenerated(
      (db) => db.pagesOfMaterial(materialId).get(),
    );
    final pageIds = [for (final page in pages) page.id];
    if (pageIds.isNotEmpty) {
      await txn.executor.execute(
        'INSERT OR REPLACE INTO app_meta (key,value,updated_at) VALUES (?,?,?)',
        [
          'material_delete:$materialId',
          jsonEncode({'id': materialId, 'pages': pageIds}),
          txn.stamp,
        ],
      );
      txn.touchTable('app_meta');
      for (final pageId in pageIds) {
        await updateRow(
          txn.executor,
          'material_page',
          {'deleted_at': txn.stamp, 'updated_at': txn.stamp},
          where: 'id = ?',
          whereArgs: [pageId],
        );
      }
      txn.touchTable('material_page');
      await txn.enqueueOutboxBatch('material_page', pageIds);
    }
    await txn.softDeleteValues('material', materialId);
  }
}

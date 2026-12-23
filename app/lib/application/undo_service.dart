import 'dart:convert';

import '../data/db/undo_changes.dart';
import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../domain/models/sync_conflict.dart';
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
    if (payload['version'] != 2) {
      throw const UserFailure('撤销记录格式无法识别');
    }
    try {
      final conflicts = await UndoChanges.restore(txn, payload['changes']);
      if (conflicts.isNotEmpty) {
        final labels = {
          for (final conflict in conflicts)
            if (conflict.table == 'material_page' && conflict.pageNo != null)
              '材料第 ${conflict.pageNo} 页'
            else
              syncTableLabels[conflict.table] ?? '相关记录',
        };
        final names = labels.take(3).join('、');
        final subject = labels.length > 3 ? '$names 等记录' : names;
        throw UserFailure('$subject已更改或有新的引用，无法撤销');
      }
    } on FormatException {
      throw const UserFailure('撤销记录格式无法识别');
    }
  }
}

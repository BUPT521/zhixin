/// 本地操作撤销回执与待同步队列条目（01 `action_receipt`、`sync_outbox`）。
library;

/// 一条短周期操作撤销回执；不进入云端同步。
class ActionReceipt {
  const ActionReceipt({
    required this.id,
    required this.actionKind,
    required this.summary,
    required this.undoPayloadJson,
    this.conversationId,
    this.revertedAt,
    required this.createdAt,
    required this.expiresAt,
  });

  final String id;
  final String actionKind;
  final String summary;
  final String undoPayloadJson;
  final String? conversationId;
  final DateTime? revertedAt;
  final DateTime createdAt;
  final DateTime expiresAt;

  bool get reverted => revertedAt != null;
  bool isExpiredAt(DateTime now) => !expiresAt.isAfter(now.toUtc());
}

/// 本地待推送行变更队列条目（`(table_name, row_id)` 主键去重）。
class SyncOutboxEntry {
  const SyncOutboxEntry({
    required this.tableName,
    required this.rowId,
    required this.queuedAt,
  });

  final String tableName;
  final String rowId;
  final DateTime queuedAt;
}

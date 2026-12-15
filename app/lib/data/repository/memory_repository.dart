import '../../domain/models/memory_draft.dart' show memoryContentLimit;
import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import '../../domain/models/memory.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 长期记忆（01 `memory`）与本机使用统计（`memory_usage`）。
///
/// 记忆是扁平自由文本条目，只保留内容、固定标记、归属与可选有效期；使用统计
/// 不按设备聚类、不进入 Sync v2，只在 `.zhixin.zip` 迁移时随包带走
/// （ADR-0124 决定第 2、3 条）。
class MemoryRepository {
  MemoryRepository(this._db, {Clock clock = systemClock}) : _clock = clock;

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static Memory _fromParts({
    required String id,
    required String? goalId,
    required String? materialId,
    required String content,
    required bool isPinned,
    required String? validUntil,
    required String sourceKind,
    required String? sourceId,
    required String createdAt,
    required String updatedAt,
    required String? deletedAt,
    required int recallCount,
    required int searchCount,
    required String? lastUsedAt,
  }) => Memory(
    id: id,
    goalId: goalId,
    materialId: materialId,
    content: content,
    isPinned: isPinned,
    validUntil: optionalDateTime(validUntil),
    sourceKind: MemorySourceKind.fromValue(sourceKind),
    sourceId: sourceId,
    createdAt: optionalDateTime(createdAt),
    updatedAt: optionalDateTime(updatedAt),
    deletedAt: optionalDateTime(deletedAt),
    recallCount: recallCount,
    searchCount: searchCount,
    lastUsedAt: optionalDateTime(lastUsedAt),
  );

  Future<List<Memory>> list({
    bool includeDeleted = false,
    String? goalId,
    String? materialId,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db.listMemories(includeDeleted ? 1 : 0, goalId, materialId).get(),
    );
    return [
      for (final row in rows)
        _fromParts(
          id: row.id,
          goalId: row.goalId,
          materialId: row.materialId,
          content: row.content,
          isPinned: row.isPinned,
          validUntil: row.validUntil,
          sourceKind: row.sourceKind,
          sourceId: row.sourceId,
          createdAt: row.createdAt,
          updatedAt: row.updatedAt,
          deletedAt: row.deletedAt,
          recallCount: row.recallCount,
          searchCount: row.searchCount,
          lastUsedAt: row.lastUsedAt,
        ),
    ];
  }

  Future<Memory?> byId(String id, {WriteTransaction? transaction}) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.memoryById(id).getSingleOrNull(),
    );
    if (row == null) return null;
    return _fromParts(
      id: row.id,
      goalId: row.goalId,
      materialId: row.materialId,
      content: row.content,
      isPinned: row.isPinned,
      validUntil: row.validUntil,
      sourceKind: row.sourceKind,
      sourceId: row.sourceId,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      deletedAt: row.deletedAt,
      recallCount: row.recallCount,
      searchCount: row.searchCount,
      lastUsedAt: row.lastUsedAt,
    );
  }

  /// 组装上下文时取用的有效记忆：范围匹配、未过期，固定常驻条目排在最前。
  Future<List<Memory>> activeForContext({
    required DateTime now,
    String? goalId,
    String? materialId,
    int? limit = 40,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db
          .memoriesForContext(
            formatDateTime(now),
            goalId,
            materialId,
            limit,
          )
          .get(),
    );
    return [
      for (final row in rows)
        _fromParts(
          id: row.id,
          goalId: row.goalId,
          materialId: row.materialId,
          content: row.content,
          isPinned: row.isPinned,
          validUntil: row.validUntil,
          sourceKind: row.sourceKind,
          sourceId: row.sourceId,
          createdAt: row.createdAt,
          updatedAt: row.updatedAt,
          deletedAt: row.deletedAt,
          recallCount: row.recallCount,
          searchCount: row.searchCount,
          lastUsedAt: row.lastUsedAt,
        ),
    ];
  }

  Future<String> create({
    String? id,
    String? goalId,
    String? materialId,
    required String content,
    bool isPinned = false,
    DateTime? validUntil,
    MemorySourceKind sourceKind = MemorySourceKind.user,
    String? sourceId,
    WriteTransaction? transaction,
  }) async {
    final text = content.trim();
    if (text.isEmpty) throw ArgumentError('记忆内容不能为空');
    if (text.runes.length > memoryContentLimit) {
      throw ArgumentError('记忆内容不能超过 $memoryContentLimit 个字');
    }
    final memoryId = id ?? newUuidV7();
    await _scope(
      transaction,
      (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.insertMemory(
            memoryId,
            goalId,
            materialId,
            text,
            isPinned,
            validUntil == null ? null : formatDateTime(validUntil),
            sourceKind.value,
            sourceId,
            txn.stamp,
          ),
        );
        await txn.enqueueOutbox('memory', memoryId);
      },
    );
    return memoryId;
  }

  Future<void> updateContent(
    String id, {
    required String content,
    String? goalId,
    String? materialId,
    bool isPinned = false,
    DateTime? validUntil,
    WriteTransaction? transaction,
  }) async {
    final text = content.trim();
    if (text.isEmpty) throw ArgumentError('记忆内容不能为空');
    if (text.runes.length > memoryContentLimit) {
      throw ArgumentError('记忆内容不能超过 $memoryContentLimit 个字');
    }
    await _scope(
      transaction,
      (txn) => txn.updateValues('memory', id, {
        'content': text,
        'goal_id': goalId,
        'material_id': materialId,
        'is_pinned': isPinned,
        'valid_until': validUntil == null ? null : formatDateTime(validUntil),
      }),
    );
  }

  Future<void> delete(
    String id, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.softDeleteMemory(txn.stamp, id),
      );
      await txn.enqueueOutbox('memory', id);
    },
  );

  Future<void> restore(
    String id, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) async {
      await txn.executor.writeGenerated((db) => db.restoreMemory(txn.stamp, id));
      await txn.enqueueOutbox('memory', id);
    },
  );

  /// 记一次召回：条目正文被带入本轮上下文。
  Future<void> recordRecall(String memoryId) async {
    await _tx.run(
      (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.recordMemoryRecall(memoryId, txn.stamp),
        );
        txn.touchTable('memory_usage');
      },
    );
  }

  /// 记一次主动搜索命中。
  Future<void> recordSearch(String memoryId) async {
    await _tx.run(
      (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.recordMemorySearch(memoryId, txn.stamp),
        );
        txn.touchTable('memory_usage');
      },
    );
  }

  Future<MemoryUsage?> usageOf(String memoryId) async {
    final row = await _db.selectGenerated(
      (db) => db.usageOfMemory(memoryId).getSingleOrNull(),
    );
    if (row == null) return null;
    return MemoryUsage(
      memoryId: row.memoryId,
      recallCount: row.recallCount,
      searchCount: row.searchCount,
      lastUsedAt: optionalDateTime(row.lastUsedAt),
    );
  }

  Future<List<MemoryUsage>> allUsages() async {
    final rows = await _db.selectGenerated(
      (db) => db.listAllMemoryUsages().get(),
    );
    return [
      for (final row in rows)
        MemoryUsage(
          memoryId: row.memoryId,
          recallCount: row.recallCount,
          searchCount: row.searchCount,
          lastUsedAt: optionalDateTime(row.lastUsedAt),
        ),
    ];
  }
}

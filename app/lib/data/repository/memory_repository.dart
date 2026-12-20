import '../../domain/models/memory_draft.dart' show memoryContentLimit;
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import '../../domain/models/memory.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 长期记忆（01 `memory`）。
///
/// 记忆是扁平自由文本条目，只保留内容、置顶常驻标记、可选有效期与来源标识
/// （供复习防剧透隔离按来源排除），不再维护作用域或本机使用热度表。
class MemoryRepository {
  MemoryRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static Memory _fromParts({
    required String id,
    required String content,
    required bool isPinned,
    required String? validUntil,
    required String sourceKind,
    required String? sourceId,
    required String createdAt,
    required String updatedAt,
    required String? deletedAt,
  }) => Memory(
    id: id,
    content: content,
    isPinned: isPinned,
    validUntil: optionalDateTime(validUntil),
    sourceKind: MemorySourceKind.fromValue(sourceKind),
    sourceId: sourceId,
    createdAt: optionalDateTime(createdAt),
    updatedAt: optionalDateTime(updatedAt),
    deletedAt: optionalDateTime(deletedAt),
  );

  Future<List<Memory>> list({bool includeDeleted = false}) async {
    final rows = await _db.selectGenerated(
      (db) => db.listMemories(includeDeleted ? 1 : 0).get(),
    );
    return [
      for (final row in rows)
        _fromParts(
          id: row.id,
          content: row.content,
          isPinned: row.isPinned,
          validUntil: row.validUntil,
          sourceKind: row.sourceKind,
          sourceId: row.sourceId,
          createdAt: row.createdAt,
          updatedAt: row.updatedAt,
          deletedAt: row.deletedAt,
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
      content: row.content,
      isPinned: row.isPinned,
      validUntil: row.validUntil,
      sourceKind: row.sourceKind,
      sourceId: row.sourceId,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      deletedAt: row.deletedAt,
    );
  }

  /// 组装上下文时取用的有效记忆：未过期，置顶常驻条目与最近更新排在前面。
  Future<List<Memory>> activeForContext({
    required DateTime now,
    int? limit = 40,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db.memoriesForContext(formatDateTime(now), limit).get(),
    );
    return [
      for (final row in rows)
        _fromParts(
          id: row.id,
          content: row.content,
          isPinned: row.isPinned,
          validUntil: row.validUntil,
          sourceKind: row.sourceKind,
          sourceId: row.sourceId,
          createdAt: row.createdAt,
          updatedAt: row.updatedAt,
          deletedAt: row.deletedAt,
        ),
    ];
  }

  Future<String> create({
    String? id,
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
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.insertMemory(
          memoryId,
          text,
          isPinned,
          validUntil == null ? null : formatDateTime(validUntil),
          sourceKind.value,
          sourceId,
          txn.stamp,
        ),
      );
      await txn.enqueueOutbox('memory', memoryId);
    });
    return memoryId;
  }

  Future<void> updateContent(
    String id, {
    required String content,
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
        'is_pinned': isPinned,
        'valid_until': validUntil == null ? null : formatDateTime(validUntil),
      }),
    );
  }

  Future<void> delete(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.softDeleteMemory(txn.stamp, id),
        );
        await txn.enqueueOutbox('memory', id);
      });

  Future<void> restore(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.restoreMemory(txn.stamp, id),
        );
        await txn.enqueueOutbox('memory', id);
      });
}

import 'dart:convert';

import '../../domain/models/memory_draft.dart' show memoryContentLimit;
import '../db/drift/app_database.dart' show MemoryOriginsResult;
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import 'link_repository.dart' as links;
import '../../domain/models/memory.dart';
import '../../domain/models/zhixin_link.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 长期记忆（01 `memory`）。
///
/// 记忆是扁平自由文本条目，只保留内容、置顶常驻标记、可选有效期与出处链接
/// （ADR-0155 第 5 条），不再维护作用域或本机使用热度表。
class MemoryRepository {
  MemoryRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  /// 只核对这一轮引用过的记忆，其他条目的增删不影响当前回答。
  Future<bool> currentForAnswer(Iterable<Memory> selected) async {
    final expected = {for (final item in selected) item.id: item};
    if (expected.isEmpty) return true;
    final rows = await _db.selectGenerated(
      (db) => db.memoriesForAnswer(jsonEncode(expected.keys.toList())).get(),
    );
    if (rows.length != expected.length) return false;
    for (final row in rows) {
      final item = expected[row.id]!;
      if (item.content != row.content ||
          item.isPinned != row.isPinned ||
          item.validUntil != optionalDateTime(row.validUntil)) {
        return false;
      }
    }
    return true;
  }

  /// 一条记忆可能指向几次不同的讨论、作答和原文，列表按页一次读取。
  Future<List<MemoryOriginsResult>> origins(Iterable<String> memoryIds) =>
      _db.selectGenerated(
        (db) => db.memoryOrigins(jsonEncode(memoryIds.toList())).get(),
      );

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
    required String createdAt,
    required String updatedAt,
    required String? deletedAt,
  }) => Memory(
    id: id,
    content: content,
    isPinned: isPinned,
    validUntil: optionalDateTime(validUntil),
    createdAt: optionalDateTime(createdAt),
    updatedAt: optionalDateTime(updatedAt),
    deletedAt: optionalDateTime(deletedAt),
  );

  /// 给一批记忆补上 `origin` 指向的出处；出处变化不改记忆行本身。
  Future<List<Memory>> _withLinks(
    List<Memory> items, {
    WriteTransaction? transaction,
  }) async {
    if (items.isEmpty) return items;
    final executor = writeExecutor(transaction, _db);
    final related = await links.relations(
      executor,
      'memory',
      items.map((memory) => memory.id),
    );
    return [
      for (final memory in items)
        if (related[memory.id]?.origin case final origin?)
          memory.copyWith(link: origin)
        else
          memory,
    ];
  }

  /// 已删除列表只保留仍有正文的记忆，回收站清理后的同步墓碑不再展示。
  Future<List<Memory>> list({bool includeDeleted = false}) async {
    final rows = await _db.selectGenerated(
      (db) => db.listMemories(includeDeleted ? 1 : 0).get(),
    );
    return _withLinks([
      for (final row in rows)
        if (row.deletedAt == null || row.content.isNotEmpty)
          _fromParts(
            id: row.id,
            content: row.content,
            isPinned: row.isPinned,
            validUntil: row.validUntil,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt,
            deletedAt: row.deletedAt,
          ),
    ]);
  }

  Future<Memory?> byId(String id, {WriteTransaction? transaction}) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.memoryById(id).getSingleOrNull(),
    );
    if (row == null) return null;
    final items = await _withLinks([
      _fromParts(
        id: row.id,
        content: row.content,
        isPinned: row.isPinned,
        validUntil: row.validUntil,
        createdAt: row.createdAt,
        updatedAt: row.updatedAt,
        deletedAt: row.deletedAt,
      ),
    ], transaction: transaction);
    return items.first;
  }

  /// 组装上下文时取用的有效记忆：未过期，置顶常驻条目与最近更新排在前面。
  Future<List<Memory>> activeForContext({
    required DateTime now,
    int? limit = 40,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db.memoriesForContext(formatDateTime(now), limit).get(),
    );
    return _withLinks([
      for (final row in rows)
        _fromParts(
          id: row.id,
          content: row.content,
          isPinned: row.isPinned,
          validUntil: row.validUntil,
          createdAt: row.createdAt,
          updatedAt: row.updatedAt,
          deletedAt: row.deletedAt,
        ),
    ]);
  }

  Future<String> create({
    String? id,
    required String content,
    bool isPinned = false,
    DateTime? validUntil,
    ZhixinLink? link,
    WriteTransaction? transaction,
  }) async {
    final text = content.trim();
    if (text.isEmpty) throw ArgumentError('记忆内容不能为空');
    if (text.runes.length > memoryContentLimit) {
      throw ArgumentError('记忆内容不能超过 $memoryContentLimit 个字');
    }
    final memoryId = id ?? newUuidV7();
    await _scope(transaction, (txn) async {
      await txn.writeSynced(
        'memory',
        memoryId,
        (db) => db.insertMemory(
          memoryId,
          text,
          isPinned,
          validUntil == null ? null : formatDateTime(validUntil),
          txn.stamp,
        ),
      );
      await links.setOrigin(txn, 'memory', memoryId, link);
    });
    return memoryId;
  }

  Future<void> updateContent(
    String id, {
    required String content,
    bool isPinned = false,
    DateTime? validUntil,
    ZhixinLink? link,
    WriteTransaction? transaction,
  }) async {
    final text = content.trim();
    if (text.isEmpty) throw ArgumentError('记忆内容不能为空');
    if (text.runes.length > memoryContentLimit) {
      throw ArgumentError('记忆内容不能超过 $memoryContentLimit 个字');
    }
    await _scope(transaction, (txn) async {
      await txn.writeSynced(
        'memory',
        id,
        (db) => db.updateMemoryContent(
          text,
          isPinned,
          validUntil == null ? null : formatDateTime(validUntil),
          txn.stamp,
          id,
        ),
      );
      if (link != null) await links.setOrigin(txn, 'memory', id, link);
    });
  }

  Future<void> delete(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.writeSynced(
          'memory',
          id,
          (db) => db.softDeleteMemory(txn.stamp, id),
        );
      });

  Future<void> restore(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        // 记忆页打开后条目可能已被清理或还原，写入前在同一事务内复核。
        final deletedAt = await txn.executor.selectGenerated(
          (db) => db.trashDeletion('memory', id).getSingleOrNull(),
        );
        if (deletedAt == null) return;
        await txn.writeSynced(
          'memory',
          id,
          (db) => db.restoreMemory(txn.stamp, id),
        );
      });
}

import 'dart:convert';

import '../../domain/rules/time_format.dart';
import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

class TrashRepository {
  static String _targets(
    String table,
    String id,
    List<(String, String)> children,
  ) => jsonEncode([
    [table, id],
    for (final (t, key) in children) [t, key],
  ]);

  final RawDatabase _db;
  TrashRepository(this._db);
  Future<List<TrashedTagsResult>> trashedTags() =>
      _db.selectGenerated((db) => db.trashedTags().get());
  Future<List<TrashedItemsResult>> trashedItems() =>
      _db.selectGenerated((db) => db.trashedItems().get());
  Future<List<TrashedMemoriesResult>> trashedMemories() =>
      _db.selectGenerated((db) => db.trashedMemories().get());
  Future<List<TrashedQuestionsResult>> trashedQuestions() =>
      _db.selectGenerated((db) => db.trashedQuestions().get());
  Future<Map<String, List<String>>> trashQuestionImages(
    List<String> ids,
  ) async {
    final rows = await _db.selectGenerated(
      (db) => db.trashQuestionImages(jsonEncode(ids)).get(),
    );
    final grouped = <String, List<String>>{};
    for (final row in rows) {
      (grouped[row.questionId] ??= []).add(row.imageHashesJson);
    }
    return grouped;
  }

  Future<List<TrashedMaterialsResult>> trashedMaterials() =>
      _db.selectGenerated((db) => db.trashedMaterials().get());
  Future<Map<String, List<TrashPagesResult>>> trashPages(
    List<String> ids,
  ) async {
    final rows = await _db.selectGenerated(
      (db) => db.trashPages(jsonEncode(ids)).get(),
    );
    final grouped = <String, List<TrashPagesResult>>{};
    for (final row in rows) {
      (grouped[row.materialId] ??= []).add(row);
    }
    return grouped;
  }

  Future<List<TrashedConversationsResult>> trashedConversations() =>
      _db.selectGenerated((db) => db.trashedConversations().get());
  Future<Map<String, List<TrashMessagesResult>>> trashMessages(
    List<String> ids,
  ) async {
    final rows = await _db.selectGenerated(
      (db) => db.trashMessages(jsonEncode(ids)).get(),
    );
    final grouped = <String, List<TrashMessagesResult>>{};
    for (final row in rows) {
      (grouped[row.conversationId] ??= []).add(row);
    }
    return grouped;
  }

  Future<bool> current(
    WriteTransaction txn,
    String table,
    String id,
    DateTime deletedAt,
  ) async {
    final stored = await txn.executor.selectGenerated(
      (db) => db.trashDeletion(table, id).getSingleOrNull(),
    );
    return sameStoredInstant(stored, deletedAt.toUtc().toIso8601String());
  }

  /// 先返回最深层的子行，以便按外键依赖顺序删除。
  Future<List<(String, String)>> _descendants(
    WriteTransaction txn,
    String table,
    String id,
  ) => txn.executor.selectGenerated((db) async {
    if (table == 'material') {
      return [
        for (final page in await db.pagesOf(id).get()) ('material_page', page),
      ];
    }
    if (table != 'question' && table != 'conversation') return [];
    final attempts = table == 'question'
        ? await db.attemptsOf(id).get()
        : <String>[];
    final threads = table == 'conversation'
        ? [id]
        : await db.discussionsOf(jsonEncode(attempts)).get();
    return [
      for (final message in await db.messagesOf(jsonEncode(threads)).get())
        ('message', message),
      if (table == 'question')
        for (final thread in threads) ('conversation', thread),
      for (final attempt in attempts) ('attempt', attempt),
    ];
  });

  Future<bool> clear(
    WriteTransaction txn,
    String table,
    String id, {
    required bool syncActive,
  }) async {
    final children = await _descendants(txn, table, id);
    final targets = _targets(table, id, children);
    if (syncActive) {
      final pending = await txn.executor.selectGenerated(
        (db) => db.pendingDeletes(targets).get(),
      );
      if (pending.isNotEmpty) return false;
    }
    final links = await txn.executor.selectGenerated(
      (db) => db.activeLinkIds(targets).get(),
    );
    for (final key in links) {
      await txn.writeSynced(
        'link',
        key,
        (db) => db.softDeleteLink(txn.stamp, key),
      );
    }
    for (final (child, key) in children) {
      await txn.executor.writeGenerated(
        (db) => db.removeOutboxEntry(child, key),
      );
      await txn.executor.writeGenerated(
        (db) => switch (child) {
          'attempt' => db.purgeAttempt(key),
          'conversation' => db.purgeConversation(key),
          'message' => db.purgeMessage(key),
          'material_page' => db.purgeMaterialPage(key),
          _ => throw StateError('未知的回收站子表 $child'),
        },
      );
      txn.touchTable(child);
    }
    if (children.isNotEmpty) txn.touchTable('sync_outbox');
    await txn.writeSynced(
      table,
      id,
      (db) => switch (table) {
        'tag' => db.clearDeletedTag(txn.stamp, id),
        'material' => db.clearDeletedMaterial(txn.stamp, id),
        'question' => db.clearDeletedQuestion(txn.stamp, id),
        'plan_item' => db.clearDeletedItem(txn.stamp, id),
        'memory' => db.clearDeletedMemory(txn.stamp, id),
        'conversation' => db.clearDeletedConversation(txn.stamp, id),
        _ => throw StateError('未知的回收站表 $table'),
      },
    );
    return true;
  }
}

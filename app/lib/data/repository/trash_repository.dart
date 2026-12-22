import 'dart:convert';

import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

class TrashRepository {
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
  Future<List<TrashedMaterialsResult>> trashedMaterials() =>
      _db.selectGenerated((db) => db.trashedMaterials().get());
  Future<List<TrashPagesResult>> trashPages(String id) =>
      _db.selectGenerated((db) => db.trashPages(id).get());
  Future<List<TrashedConversationsResult>> trashedConversations() =>
      _db.selectGenerated((db) => db.trashedConversations().get());
  Future<List<TrashMessagesResult>> trashMessages(String id) =>
      _db.selectGenerated((db) => db.trashMessages(id).get());
  Future<List<String>> pagesOf(String id) =>
      _db.selectGenerated((db) => db.pagesOf(id).get());
  Future<List<String>> attemptsOf(String id) =>
      _db.selectGenerated((db) => db.attemptsOf(id).get());
  Future<List<String>> messagesOf(String id) =>
      _db.selectGenerated((db) => db.messagesOf(id).get());
  Future<List<String>> discussionsOf(String id) =>
      _db.selectGenerated((db) => db.discussionsOf(id).get());
  Future<List<String>> openAttempts(String id) =>
      _db.selectGenerated((db) => db.openAttempts(id).get());

  Future<bool> pending(String table, List<String> ids) => _db.selectGenerated(
    (db) async =>
        (await db.pendingDeletes(table, jsonEncode(ids)).get()).isNotEmpty,
  );
  Future<List<String>> linkIds(WriteTransaction txn, String table, String id) =>
      txn.executor.selectGenerated((db) => db.activeLinkIds(table, id).get());
  Future<void> removePending(WriteTransaction txn, String table, String id) =>
      txn.executor.writeGenerated((db) => db.removeOutboxEntry(table, id));
  Future<void> clearManifest(WriteTransaction txn, String prefix, String id) =>
      txn.executor.writeGenerated(
        (db) => db.clearManifest('$prefix$id', '$prefix:$id'),
      );

  Future<void> purgeDescendants(
    WriteTransaction txn,
    List<(String, String)> rows,
  ) async {
    for (final (table, id) in rows) {
      await txn.executor.writeGenerated(
        (db) => switch (table) {
          'attempt' => db.purgeAttempt(id),
          'conversation' => db.purgeConversation(id),
          'message' => db.purgeMessage(id),
          'material_page' => db.purgeMaterialPage(id),
          _ => throw StateError('未知的回收站子表 $table'),
        },
      );
      txn.touchTable(table);
    }
  }
}

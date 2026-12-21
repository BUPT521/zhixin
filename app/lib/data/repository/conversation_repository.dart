import 'link_repository.dart' as links;

import 'dart:convert';

import '../../domain/models/chat_message.dart';
import '../../domain/models/chat_message_payload.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/study.dart' show Tag;
import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 单流对话工作区（01 `conversation` 与 `message`，ADR-0155）。
///
/// `conversation.attempt_id` 非空时表示该次作答的专属求助线程，为空时表示自由
/// 讨论；消息行不再挂题目与作答外键，聚焦信息写进 `structured_json`。
class ConversationRepository {
  ConversationRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  /// 把一行消息还原成领域模型。
  ///
  /// 43 的消息 JSON 用 `material_page/<页主键>` 表达引用，页主键由材料编号与
  /// 页码推出；读回时由 [pageRefs] 一次性查回页与材料的对应关系，供引用卡片
  /// 跳转与上下文定位使用。
  static ChatMessage messageFromRow(
    MessageRow row, {
    Map<String, (String, int)> pageRefs = const {},
    String? attemptId,
  }) => ChatMessage(
    id: row.id,
    conversationId: row.conversationId,
    role: MessageRole.fromValue(row.role),
    helpKind: MessageHelpKind.fromNullableValue(row.helpKind),
    content: row.content,
    imageHashes: ChatMessage.decodeHashes(row.imageHashesJson),
    payload: ChatMessagePayload.decode(row.structuredJson, pages: pageRefs),
    attemptIdOverride: attemptId,
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  /// 一批消息 JSON 里出现的材料页引用，一次查询补齐页与材料的对应关系。
  Future<Map<String, (String, int)>> pageRefs(
    Iterable<MessageRow> rows, {
    WriteTransaction? transaction,
  }) async {
    final ids = <String>{};
    final pattern = RegExp(r'material_page/([0-9a-fA-F-]{20,})');
    for (final row in rows) {
      final raw = row.structuredJson;
      if (raw == null) continue;
      for (final match in pattern.allMatches(raw)) {
        ids.add(match.group(1)!);
      }
    }
    if (ids.isEmpty) return const {};
    final executor = writeExecutor(transaction, _db);
    final pages = await executor.rawQuery(
      'SELECT id, material_id, page_no FROM material_page '
      'WHERE id IN (SELECT value FROM json_each(?))',
      [jsonEncode(ids.toList())],
    );
    return {
      for (final page in pages)
        'material_page/${page['id']}': (
          page['material_id'] as String,
          page['page_no'] as int,
        ),
    };
  }

  Future<List<ChatMessage>> _messages(
    List<MessageRow> rows, {
    WriteTransaction? transaction,
  }) async {
    final pages = await pageRefs(rows, transaction: transaction);
    return [for (final row in rows) messageFromRow(row, pageRefs: pages)];
  }

  Future<ConversationRecord?> byId(
    String id, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.conversationById(id).getSingleOrNull(),
    );
    if (row == null) return null;
    final record = ConversationRecord(
      id: row.id,
      goalId: row.goalId,
      materialId: row.materialId,
      attemptId: row.attemptId,
      title: row.title,
      createdAt: optionalDateTime(row.createdAt),
      updatedAt: optionalDateTime(row.updatedAt),
      deletedAt: optionalDateTime(row.deletedAt),
      materialTitle: row.materialTitle,
      messageCount: row.messageCount,
      questionCount: row.questionCount,
      preview: row.firstUserMessage,
    );
    final hydrated = await _withTags([record], transaction: transaction);
    return hydrated.single;
  }

  /// 给一批讨论补上全部标签（清单 B5）。
  Future<List<ConversationRecord>> _withTags(
    List<ConversationRecord> items, {
    WriteTransaction? transaction,
  }) async {
    if (items.isEmpty) return items;
    final executor = writeExecutor(transaction, _db);
    final related = await links.relations(
      executor,
      'conversation',
      items.map((item) => item.id),
    );
    return [
      for (final item in items)
        item.copyWith(tags: related[item.id]?.tagItems ?? const []),
    ];
  }

  /// 某次作答的专属求助线程；还没有时为 `null`。
  Future<ConversationRecord?> byAttempt(
    String attemptId, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.conversationForAttempt(attemptId).getSingleOrNull(),
    );
    if (row == null) return null;
    return byId(row.id, transaction: transaction);
  }

  /// 记录列表，按最近更新时间倒序，带出消息条数、最后一条消息摘要与末尾用户消息。
  ///
  /// [after] 是上一页最后一条记录的 `(updatedAt, id)`，按游标继续读，写入与翻页
  /// 并发时不会跳行。
  Future<List<ConversationRecord>> list({
    String? goalId,
    String? materialId,
    int? limit = 200,
    ({String updatedAt, String id})? after,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db
          .conversationRecords(
            goalId,
            materialId,
            after?.updatedAt,
            after?.id,
            limit,
          )
          .get(),
    );
    final items = [
      for (final row in rows)
        ConversationRecord(
          id: row.id,
          goalId: row.goalId,
          materialId: row.materialId,
          attemptId: row.attemptId,
          title: row.title,
          createdAt: optionalDateTime(row.createdAt),
          updatedAt: optionalDateTime(row.updatedAt),
          deletedAt: optionalDateTime(row.deletedAt),
          materialTitle: row.materialTitle,
          messageCount: row.messageCount,
          questionCount: row.questionCount,
          preview: row.preview,
          lastUserMessage: row.lastUserMessage,
          lastMessageAt: optionalDateTime(row.lastMessageAt),
        ),
    ];
    return _withTags(items);
  }

  /// “继续上次”的候选记录：按最近活跃取前 [limit] 条。
  Future<List<ConversationRecord>> recentlyActive({int limit = 4}) async {
    if (limit <= 0) return const [];
    final rows = await _db.selectGenerated(
      (db) => db.recentlyActiveRecords(limit).get(),
    );
    final items = [
      for (final row in rows)
        ConversationRecord(
          id: row.id,
          goalId: row.goalId,
          materialId: row.materialId,
          attemptId: row.attemptId,
          title: row.title,
          createdAt: optionalDateTime(row.createdAt),
          updatedAt: optionalDateTime(row.updatedAt),
          deletedAt: optionalDateTime(row.deletedAt),
          materialTitle: row.materialTitle,
          messageCount: row.messageCount,
          questionCount: row.questionCount,
          preview: row.preview,
          lastUserMessage: row.lastUserMessage,
          lastMessageAt: optionalDateTime(row.lastMessageAt),
        ),
    ];
    return _withTags(items);
  }

  /// 新建一条讨论；标题可由调用方给出，为空时由界面按首条消息派生。
  Future<String> create({
    String? title,
    String? goalId,
    List<Tag> tags = const [],
    String? materialId,
    String? attemptId,
    WriteTransaction? transaction,
  }) async {
    final id = newUuidV7();
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.insertConversationRecord(
          id,
          attemptId,
          title?.trim() ?? '',
          txn.stamp,
        ),
      );
      await links.setPinned(txn, 'conversation', id, goalId);
      if (tags.isNotEmpty) {
        await links.replaceTagLinks(txn, 'conversation', id, tags);
      }
      await links.setMaterial(txn, 'conversation', id, materialId, null);
      await txn.enqueueOutbox('conversation', id);
    });
    return id;
  }

  Future<void> setTitle(
    String id,
    String title, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.updateConversationTitle(title.trim(), txn.stamp, id),
    );
    await txn.enqueueOutbox('conversation', id);
  });

  Future<void> setGoal(
    String id,
    String? goalId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.setPinned(txn, 'conversation', id, goalId);
    await txn.executor.writeGenerated(
      (db) => db.setConversationGoal(txn.stamp, id),
    );
    await txn.enqueueOutbox('conversation', id);
  });

  /// 整体替换讨论的标签列表（清单 B5）。
  Future<void> setTagList(
    String id,
    List<Tag> tags, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.replaceTagLinks(txn, 'conversation', id, tags);
    await txn.updateValues('conversation', id, {'updated_at': txn.stamp});
  });

  /// 给讨论补一个标签。
  Future<void> addTag(String id, Tag tag, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await links.addTagLink(txn, 'conversation', id, tag);
        await txn.updateValues('conversation', id, {'updated_at': txn.stamp});
      });

  /// 解除讨论与一个标签的关联；标签本身不删除。
  Future<void> removeTag(
    String id,
    String tagId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.removeTagLink(txn, 'conversation', id, tagId);
    await txn.updateValues('conversation', id, {'updated_at': txn.stamp});
  });

  Future<void> setMaterial(
    String id, {
    required String? materialId,
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.setMaterial(txn, 'conversation', id, materialId, null);
    await txn.executor.writeGenerated(
      (db) => db.setConversationMaterial(txn.stamp, id),
    );
    await txn.enqueueOutbox('conversation', id);
  });

  /// 把讨论标记为某次作答的专属求助线程，或清空关联恢复自由讨论。
  Future<void> setAttempt(
    String id, {
    required String? attemptId,
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.setConversationAttempt(attemptId, txn.stamp, id),
    );
    await txn.enqueueOutbox('conversation', id);
  });

  Future<void> touch(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.recordLastMessageTime(txn.stamp, id),
        );
        await txn.enqueueOutbox('conversation', id);
      });

  /// 软删除一条讨论：讨论与它的消息都置删除时间，题目本身保留在题库里。
  ///
  /// 返回被这条讨论引用过的图片哈希，调用方据此决定是否回收附件。
  Future<List<String>> delete(
    String id, {
    String? deletionId,
    WriteTransaction? transaction,
  }) async {
    return _scope(transaction, (txn) async {
      if (await byId(id, transaction: txn) == null) {
        throw StateError('讨论已删除或不存在');
      }
      final rows = await txn.executor.selectGenerated(
        (db) => db.messagesOfConversation(id).get(),
      );
      await links.cascade(txn, 'conversation', id, restore: false);
      return {
        for (final row in rows)
          ...ChatMessage.decodeHashes(row.imageHashesJson),
      }.toList();
    });
  }

  Future<bool> restore(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) => restoreDeleted(txn, id));

  /// 还原一条讨论；本机没有正文的同步墓碑不还原成空会话。
  ///
  /// 43 起不再写 `conversation_delete:` 清单（B3），可还原的判据改为标题非空，
  /// 或存在与讨论同一次删除、且正文或图片非空的消息；远端墓碑的载荷已被清空，
  /// 因此不会在这里变成一条空记录。
  static Future<bool> restoreDeleted(
    WriteTransaction txn,
    String id, {
    String? deletionId,
  }) async {
    final row = (await txn.executor.rawQuery(
      'SELECT title, attempt_id, deleted_at FROM conversation WHERE id = ?',
      [id],
    )).firstOrNull;
    if (row == null || row['deleted_at'] == null) return false;
    if (row['attempt_id'] == null) {
      final title = (row['title'] as String? ?? '').trim();
      final messages = await txn.executor.rawQuery(
        'SELECT 1 FROM message WHERE conversation_id = ? AND deleted_at = ? '
        "AND (trim(content) != '' OR image_hashes_json NOT IN ('', '[]')) "
        'LIMIT 1',
        [id, row['deleted_at']],
      );
      if (title.isEmpty && messages.isEmpty) return false;
    }
    return links.cascade(
      txn,
      'conversation',
      id,
      restore: true,
      expected: deletionId,
    );
  }

  /// 一条讨论的全部有效消息，按时间从旧到新。
  Future<List<ChatMessage>> messages(
    String conversationId, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final rows = await executor.selectGenerated(
      (db) => db.messagesOfConversation(conversationId).get(),
    );
    return _messages(rows, transaction: transaction);
  }

  /// 最近 [limit] 条消息，按时间从旧到新返回。
  Future<List<ChatMessage>> recent(
    String conversationId, {
    int? limit = 100,
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final rows = await executor.selectGenerated(
      (db) => db.recentMessages(conversationId, limit).get(),
    );
    return (await _messages(rows, transaction: transaction)).reversed.toList();
  }

  /// 分页读取较早的消息：返回这一页（从旧到新）与是否还有更早的。
  Future<({List<ChatMessage> messages, bool hasOlder})> historyPage(
    String conversationId, {
    String? beforeMessageId,
    int limit = 50,
  }) async {
    final before = beforeMessageId == null
        ? null
        : await messageById(beforeMessageId);
    final rows = await _db.selectGenerated(
      (db) => db
          .messagesPage(
            conversationId,
            before?.createdAt == null
                ? null
                : formatDateTime(before!.createdAt!),
            before?.id,
            limit + 1,
          )
          .get(),
    );
    final hasOlder = rows.length > limit;
    final page = (await _messages(rows.take(limit).toList(growable: false)))
        .reversed
        .toList(growable: false);
    return (messages: page, hasOlder: hasOlder);
  }

  Future<ChatMessage?> messageById(
    String messageId, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.messageById(messageId).getSingleOrNull(),
    );
    if (row == null) return null;
    final pages = await pageRefs([row], transaction: transaction);
    return messageFromRow(row, pageRefs: pages);
  }

  /// 这条讨论最早的一条用户消息；重答时以它为问题。
  Future<ChatMessage?> firstUserMessage(String conversationId) async {
    final rows = await messages(conversationId);
    for (final message in rows) {
      if (message.isUser) return message;
    }
    return null;
  }

  /// 这条讨论最后一条用户消息。
  Future<ChatMessage?> lastUserMessage(String conversationId) async {
    final rows = await messages(conversationId);
    for (final message in rows.reversed) {
      if (message.isUser) return message;
    }
    return null;
  }

  /// 一道题各次作答求助线程里的消息；自由讨论里提到本题的消息不再汇入。
  Future<List<ChatMessage>> messagesForQuestion(String questionId) async {
    final rows = await _db.selectGenerated(
      (db) => db.messagesForQuestionHelpThreads(questionId).get(),
    );
    final pages = await pageRefs(rows);
    final attempts = await _attemptOfConversations(
      rows.map((row) => row.conversationId),
    );
    return [
      for (final row in rows)
        messageFromRow(
          row,
          pageRefs: pages,
          attemptId: attempts[row.conversationId],
        ),
    ];
  }

  /// 一批讨论各自的求助线程归属，供消息补上作答编号。
  Future<Map<String, String>> _attemptOfConversations(
    Iterable<String> conversationIds,
  ) async {
    final ids = conversationIds.toSet().toList(growable: false);
    if (ids.isEmpty) return const {};
    final rows = await _db.rawQuery(
      'SELECT id, attempt_id FROM conversation '
      'WHERE attempt_id IS NOT NULL AND id IN (SELECT value FROM json_each(?))',
      [jsonEncode(ids)],
    );
    return {
      for (final row in rows) row['id'] as String: row['attempt_id'] as String,
    };
  }

  /// 某次作答求助线程里的消息；经 `conversation.attempt_id` 定位线程。
  Future<List<ChatMessage>> messagesForAttempt(
    String attemptId, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final conversation = await executor.selectGenerated(
      (db) => db.conversationForAttempt(attemptId).getSingleOrNull(),
    );
    if (conversation == null) return const [];
    final rows = await executor.selectGenerated(
      (db) => db.messagesOfConversation(conversation.id).get(),
    );
    final pages = await pageRefs(rows, transaction: transaction);
    return [
      for (final row in rows)
        messageFromRow(row, pageRefs: pages, attemptId: attemptId),
    ];
  }

  /// 几次作答各自收到的帮助消息档位，按作答编号分组、按时间先后排列。
  ///
  /// 回答里判断“后来有没有独立做对”时要看那次求助是提示、讲解还是批改；
  /// 这里只读档位，既不读正文，也不用按作答逐条查线程。
  Future<Map<String, List<MessageHelpKind>>> helpKindsForAttempts(
    Iterable<String> attemptIds,
  ) async {
    final ids = attemptIds.toSet().toList(growable: false);
    if (ids.isEmpty) return const {};
    final rows = await _db.selectGenerated(
      (db) => db.helpMessagesForAttempts(jsonEncode(ids)).get(),
    );
    final grouped = <String, List<MessageHelpKind>>{};
    for (final row in rows) {
      final attemptId = row.attemptId;
      final kind = MessageHelpKind.fromNullableValue(row.helpKind);
      if (attemptId == null || kind == null) continue;
      grouped.putIfAbsent(attemptId, () => <MessageHelpKind>[]).add(kind);
    }
    return grouped;
  }

  /// 追加一条消息；正文、图片与结构化补充至少要有一项。
  ///
  /// 聚焦的题目与作答不再写消息列，改为写进 `structured_json`（ADR-0155）。
  Future<ChatMessage> append(
    String conversationId, {
    required MessageRole role,
    String content = '',
    String? questionId,
    String? attemptId,
    MessageHelpKind? helpKind,
    List<String> imageHashes = const [],
    ChatMessagePayload? payload,
    WriteTransaction? transaction,
  }) async {
    if (role == MessageRole.unknown) {
      throw ArgumentError('消息角色不能为空或未知');
    }
    final text = content.trim();
    final hashes = [
      for (final hash in imageHashes)
        if (hash.trim().isNotEmpty) hash.trim(),
    ];
    var stored = payload ?? const ChatMessagePayload();
    if (questionId != null || attemptId != null) {
      stored = stored.focusedOn(questionId: questionId, attemptId: attemptId);
    }
    if (text.isEmpty && hashes.isEmpty && stored.isEmpty) {
      throw ArgumentError('消息不能为空');
    }
    final id = newUuidV7();
    final now = _clock();
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.insertConversationMessage(
          id,
          conversationId,
          role.value,
          helpKind?.value,
          text,
          ChatMessage.encodeHashes(hashes),
          stored.isEmpty ? null : stored.encode(),
          txn.stamp,
        ),
      );
      await txn.enqueueOutbox('message', id);
      await txn.executor.writeGenerated(
        (db) => db.recordLastMessageTime(txn.stamp, conversationId),
      );
      await txn.enqueueOutbox('conversation', conversationId);
    });
    return ChatMessage(
      id: id,
      conversationId: conversationId,
      role: role,
      helpKind: helpKind,
      content: text,
      imageHashes: hashes,
      payload: stored.isEmpty ? null : stored,
      createdAt: now,
    );
  }

  /// 改写一条消息的结构化补充；返回改写后的消息，消息不在时返回空。
  Future<ChatMessage?> updatePayload(
    String messageId,
    ChatMessagePayload Function(ChatMessagePayload current) change, {
    WriteTransaction? transaction,
  }) async {
    return _scope(transaction, (txn) async {
      final current = await messageById(messageId, transaction: txn);
      if (current == null) return null;
      final next = change(current.payload ?? const ChatMessagePayload());
      await txn.executor.writeGenerated(
        (db) =>
            db.setMessageStructuredState(next.encode(), txn.stamp, messageId),
      );
      await txn.enqueueOutbox('message', messageId);
      return current.copyWith(payload: next);
    });
  }

  Future<void> deleteMessage(
    String messageId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.softDeleteMessage(txn.stamp, messageId),
    );
    await txn.enqueueOutbox('message', messageId);
  });
}

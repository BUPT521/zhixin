import 'dart:convert';

import '../../domain/models/chat_message.dart';
import '../../domain/models/chat_message_payload.dart';
import '../../domain/models/conversation.dart';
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

  static ChatMessage messageFromRow(MessageRow row) => ChatMessage(
    id: row.id,
    conversationId: row.conversationId,
    role: MessageRole.fromValue(row.role),
    helpKind: MessageHelpKind.fromNullableValue(row.helpKind),
    content: row.content,
    imageHashes: ChatMessage.decodeHashes(row.imageHashesJson),
    payload: ChatMessagePayload.decode(row.structuredJson),
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  Future<ConversationRecord?> byId(
    String id, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.conversationById(id).getSingleOrNull(),
    );
    if (row == null) return null;
    return ConversationRecord(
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
    return ConversationRecord(
      id: row.id,
      goalId: row.goalId,
      materialId: row.materialId,
      attemptId: row.attemptId,
      title: row.title,
      createdAt: optionalDateTime(row.createdAt),
      updatedAt: optionalDateTime(row.updatedAt),
      deletedAt: optionalDateTime(row.deletedAt),
    );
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
    return [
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
  }

  /// “继续上次”的候选记录：按最近活跃取前 [limit] 条。
  Future<List<ConversationRecord>> recentlyActive({int limit = 4}) async {
    if (limit <= 0) return const [];
    final rows = await _db.selectGenerated(
      (db) => db.recentlyActiveRecords(limit).get(),
    );
    return [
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
  }

  /// 新建一条讨论；标题可由调用方给出，为空时由界面按首条消息派生。
  Future<String> create({
    String? title,
    String? goalId,
    String? materialId,
    String? attemptId,
    WriteTransaction? transaction,
  }) async {
    final id = newUuidV7();
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.insertConversationRecord(
          id,
          goalId,
          materialId,
          attemptId,
          title?.trim() ?? '',
          txn.stamp,
        ),
      );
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
    await txn.executor.writeGenerated(
      (db) => db.setConversationGoal(goalId, txn.stamp, id),
    );
    await txn.enqueueOutbox('conversation', id);
  });

  Future<void> setMaterial(
    String id, {
    required String? materialId,
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.setConversationMaterial(materialId, txn.stamp, id),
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
      final stamp = txn.stamp;
      final rows = await txn.executor.selectGenerated(
        (db) => db.messagesOfConversation(id).get(),
      );
      final hashes = <String>{
        for (final row in rows)
          ...ChatMessage.decodeHashes(row.imageHashesJson),
      };
      // 同一毫秒内也可能单独删除消息，恢复时只能使用本次实际隐藏的编号。
      final ids = rows.map((row) => row.id).toList();
      await txn.executor.execute(
        'INSERT OR REPLACE INTO app_meta (key,value,updated_at) VALUES (?,?,?)',
        [
          'conversation_delete:$id',
          jsonEncode({'id': deletionId ?? newUuidV7(), 'messages': ids}),
          stamp,
        ],
      );
      txn.touchTable('app_meta');
      await txn.executor.writeGenerated(
        (db) => db.softDeleteMessagesForConversation(stamp, id),
      );
      await txn.enqueueOutboxBatch('message', ids);
      await txn.executor.writeGenerated(
        (db) => db.softDeleteConversation(stamp, id),
      );
      await txn.enqueueOutbox('conversation', id);
      return hashes.toList(growable: false);
    });
  }

  Future<bool> restore(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) => restoreDeleted(txn, id));

  static Future<bool> restoreDeleted(
    WriteTransaction txn,
    String id, {
    String? deletionId,
  }) async {
    final key = 'conversation_delete:$id';
    final record = (await txn.executor.rawQuery(
      'SELECT a.value, a.updated_at AS manifest_at, c.deleted_at '
      'FROM app_meta a JOIN conversation c ON c.id=? WHERE a.key=?',
      [id, key],
    )).singleOrNull;
    if (record == null) return false;
    // 同步回写后的 deleted_at 可能带有本机时区偏移，与清单写入的 UTC 文本
    // 表示同一时刻时仍属于这次删除；字符串不同不能直接判成不一致。
    final manifestAt = record['manifest_at'] as String?;
    if (!sameStoredInstant(manifestAt, record['deleted_at'] as String?)) {
      return false;
    }
    final manifest = jsonDecode(record['value'] as String) as Map;
    if (deletionId != null && deletionId != manifest['id']) return false;
    final ids = (manifest['messages'] as List).cast<String>().toSet();
    final rows = await txn.executor.rawQuery(
      'SELECT id, deleted_at FROM message '
      'WHERE conversation_id=? AND deleted_at IS NOT NULL',
      [id],
    );
    final matching = rows
        .map((row) => row['id'] as String)
        .where(ids.contains)
        .where(
          (messageId) => rows.any(
            (row) =>
                row['id'] == messageId &&
                sameStoredInstant(manifestAt, row['deleted_at'] as String?),
          ),
        )
        .toList();
    if (matching.length != ids.length) return false;
    await txn.restoreValues('conversation', id);
    for (final messageId in matching) {
      await txn.restoreValues('message', messageId);
    }
    await txn.executor.execute('DELETE FROM app_meta WHERE key=?', [key]);
    txn.touchTable('app_meta');
    return true;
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
    return rows.map(messageFromRow).toList(growable: false);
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
    return rows.map(messageFromRow).toList(growable: false).reversed.toList();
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
    final page = rows
        .take(limit)
        .map(messageFromRow)
        .toList(growable: false)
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
    return row == null ? null : messageFromRow(row);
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
    return rows.map(messageFromRow).toList(growable: false);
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
    return rows.map(messageFromRow).toList(growable: false);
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

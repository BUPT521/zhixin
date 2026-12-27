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

  Future<bool> messagesCurrentForAnswer(
    Iterable<ChatMessage> selected, {
    String? userMessageId,
    String? goalId,
    String? materialId,
    int? linkedPageNo,
  }) async {
    final expected = {for (final item in selected) item.id: item};
    if (expected.isEmpty) return true;
    final rows = await _db.selectGenerated(
      (db) =>
          db.evidenceMessagesCurrent(jsonEncode(expected.keys.toList())).get(),
    );
    if (rows.length != expected.length) return false;
    for (final row in rows) {
      final item = expected[row.id]!;
      if (item.conversationId != row.conversationId ||
          item.role.value != row.role ||
          item.content != row.content) {
        return false;
      }
      // 本轮引用的标签或材料可能仍在学习库，但用户已解除与讨论的关联。
      if (item.id == userMessageId &&
          ((goalId != null && goalId != row.goalId) ||
              (materialId != null && materialId != row.materialId))) {
        return false;
      }
      // 同一份材料的另一页不能延续原页的授权。按打开讨论时的关联顺序核对。
      if (item.id == userMessageId && materialId != null) {
        final id = item.conversationId;
        final related = await links.relations(_db, 'conversation', [id]);
        final source = related[id]?.materials
            .where((entry) => entry.$1 == materialId)
            .firstOrNull;
        if (source != (materialId, linkedPageNo)) return false;
      }
    }
    return true;
  }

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
    attemptId: attemptId,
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
    final pages = await executor.selectGenerated(
      (db) => db.pageCoordinates(jsonEncode(ids.toList())).get(),
    );

    return {
      for (final page in pages)
        'material_page/${page.id}': (page.materialId, page.pageNo),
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
    final records = await summariesByIds([id], transaction: transaction);
    if (records.isEmpty) return null;
    final hydrated = await _withTags(records, transaction: transaction);
    return hydrated.single;
  }

  /// 每条讨论只读第一句仍能查看的提问，保留消息编号供阅读时定位。
  Future<List<RelatedRecord>> discussionsForPage(String pageId) async {
    final rows = await _db.selectGenerated(
      (db) => db.discussionsForPage(pageId).get(),
    );
    return [
      for (final row in rows)
        RelatedRecord(
          conversationId: row.id,
          title: row.title,
          content: row.excerpt,
          messageId: row.messageId,
          messageRole: MessageRole.user,
          createdAt: optionalDateTime(row.createdAt),
        ),
    ];
  }

  /// 查找页只读当前一页讨论的标题与关联题数，不加载最近讨论或逐条查标签。
  Future<List<ConversationRecord>> summariesByIds(
    Iterable<String> ids, {
    WriteTransaction? transaction,
  }) async {
    if (ids.isEmpty) return const [];
    final executor = writeExecutor(transaction, _db);
    final rows = await executor.selectGenerated(
      (db) => db.conversationsByIds(jsonEncode(ids.toList())).get(),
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
          preview: row.firstUserMessage,
        ),
    ];
  }

  /// 一次读取讨论的标签与材料关联，只有明确关联到材料页时才恢复页码。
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
        item.copyWith(
          tags: related[item.id]?.tagItems ?? const [],
          pageNo: related[item.id]?.materials
              .where((entry) => entry.$1 == item.materialId)
              .firstOrNull
              ?.$2,
        ),
    ];
  }

  /// 某次作答最早一条未删除的求助线程；还没有时为 `null`。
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
  /// 只列自由讨论：`attempt_id` 非空的求助线程由作答与题目页按编号读取，不进入
  /// 学习库的讨论页签与首屏最近讨论。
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
    int? pageNo,
    String? attemptId,
    WriteTransaction? transaction,
  }) async {
    final id = newUuidV7();
    await _scope(transaction, (txn) async {
      await txn.writeSynced(
        'conversation',
        id,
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
      await links.setMaterial(txn, 'conversation', id, materialId, pageNo);
    });
    return id;
  }

  Future<void> setGoal(
    String id,
    String? goalId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.setPinned(txn, 'conversation', id, goalId);
    await txn.writeSynced(
      'conversation',
      id,
      (db) => db.touchConversation(txn.stamp, id),
    );
  });

  /// 整体替换讨论的标签列表（清单 B5）。
  Future<void> setTagList(
    String id,
    List<Tag> tags, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.replaceTagLinks(txn, 'conversation', id, tags);
    await txn.writeSynced(
      'conversation',
      id,
      (db) => db.touchConversation(txn.stamp, id),
    );
  });

  /// 给讨论补一个标签。
  Future<void> addTag(String id, Tag tag, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await links.addTagLink(txn, 'conversation', id, tag);
        await txn.writeSynced(
          'conversation',
          id,
          (db) => db.touchConversation(txn.stamp, id),
        );
      });

  /// 解除讨论与一个标签的关联；标签本身不删除。
  Future<void> removeTag(
    String id,
    String tagId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.removeTagLink(txn, 'conversation', id, tagId);
    await txn.writeSynced(
      'conversation',
      id,
      (db) => db.touchConversation(txn.stamp, id),
    );
  });

  Future<void> setMaterial(
    String id, {
    required String? materialId,
    int? pageNo,
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await links.setMaterial(txn, 'conversation', id, materialId, pageNo);
    await txn.writeSynced(
      'conversation',
      id,
      (db) => db.touchConversation(txn.stamp, id),
    );
  });

  Future<void> touch(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.writeSynced(
          'conversation',
          id,
          (db) => db.touchConversation(txn.stamp, id),
        );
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
    final row = (await txn.executor.selectGenerated(
      (db) => db.conversationForRestore(id).get(),
    )).firstOrNull;

    if (row == null || row.deletedAt == null) return false;
    if (row.attemptId == null) {
      final title = row.title.trim();
      final messages = await txn.executor.selectGenerated(
        (db) => db.restorableMessages(id, row.deletedAt).get(),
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
    String? throughMessageId,
    bool includeContext = true,
    int limit = 50,
  }) async {
    // 查找命中的原话向前多读两条。已展开的较早一页从原有起点读起。
    if (throughMessageId != null && beforeMessageId == null) {
      final depth = await _db.selectGenerated(
        (db) => db.messageDepth(conversationId, throughMessageId).getSingle(),
      );
      final requested = depth + (includeContext ? 2 : 0);
      if (depth > 0 && requested > limit) limit = requested;
    }
    final rows = await _db.selectGenerated(
      (db) => db.messagesPage(conversationId, beforeMessageId, limit + 1).get(),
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
    return _message(row, transaction: transaction);
  }

  Future<ChatMessage?> _message(
    MessageRow? row, {
    WriteTransaction? transaction,
  }) async {
    if (row == null) return null;
    final pages = await pageRefs([row], transaction: transaction);
    return messageFromRow(row, pageRefs: pages);
  }

  /// 这条讨论最早的一条用户消息；重答时以它为问题。
  Future<ChatMessage?> firstUserMessage(String conversationId) async {
    final row = await _db.selectGenerated(
      (db) =>
          db.firstUserMessageOfConversation(conversationId).getSingleOrNull(),
    );
    return _message(row);
  }

  /// 这条讨论最后一条用户消息。
  Future<ChatMessage?> lastUserMessage(String conversationId) async {
    final row = await _db.selectGenerated(
      (db) =>
          db.lastUserMessageOfConversation(conversationId).getSingleOrNull(),
    );
    return _message(row);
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
    final rows = await _db.selectGenerated(
      (db) => db.attemptsForConversations(jsonEncode(ids)).get(),
    );

    return {for (final row in rows) row.id: row.attemptId!};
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

  /// 按作答编号分组读取应用内提示、讲解和批改记录，只取类型与时间。
  /// 没有提示或讲解记录时，不能据此认定用户独立完成了这次作答。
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
  Future<ChatMessage> append(
    String conversationId, {
    required MessageRole role,
    String content = '',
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
    final stored = payload ?? const ChatMessagePayload();
    if (text.isEmpty && hashes.isEmpty && stored.isEmpty) {
      throw ArgumentError('消息不能为空');
    }
    final id = newUuidV7();
    final createdAt = await _scope(transaction, (txn) async {
      await txn.writeSynced(
        'message',
        id,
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
      await txn.writeSynced(
        'conversation',
        conversationId,
        (db) => db.touchConversation(txn.stamp, conversationId),
      );
      return requiredDateTime(txn.stamp);
    });
    return ChatMessage(
      id: id,
      conversationId: conversationId,
      role: role,
      helpKind: helpKind,
      content: text,
      attemptId: attemptId,
      imageHashes: hashes,
      payload: stored.isEmpty ? null : stored,
      createdAt: createdAt,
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
      await txn.writeSynced(
        'message',
        messageId,
        (db) =>
            db.setMessageStructuredState(next.encode(), txn.stamp, messageId),
      );
      return current.copyWith(payload: next);
    });
  }

  /// 仅复核既有来源，不从同一讨论的其他历史消息补图。
  Future<List<String>> followupImageHashes({
    required String conversationId,
    required String currentId,
    required String sourceId,
  }) async {
    final hashes = await _db.selectGenerated(
      (db) => db
          .followupImageHashes(conversationId, currentId, sourceId)
          .getSingleOrNull(),
    );
    return ChatMessage.decodeHashes(hashes);
  }

  Future<void> deleteMessage(
    String messageId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.writeSynced(
      'message',
      messageId,
      (db) => db.softDeleteMessage(txn.stamp, messageId),
    );
  });
}

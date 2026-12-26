import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/conversation.dart';
import 'package:zhixin/domain/rules/time_format.dart';

import '../support/counting_database.dart';
import '../support/test_db.dart';

void main() {
  test('首尾提问按时间和编号定位，不读取其他消息的材料引用', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final counted = CountingDatabase(db);
    final repo = ConversationRepository(counted);
    final id = await repo.create();
    final other = await repo.create();
    for (final key in ['z', 'c', 'a', 'd', 'b', 'x', 'other']) {
      final stamp = formatDateTime(
        DateTime.utc(2026, 1, 1, key == 'z' ? 8 : 9),
      );
      await insertRow(db, 'message', {
        'id': key,
        'conversation_id': key == 'other' ? other : id,
        'role': key == 'x' ? 'assistant' : 'user',
        'content': key,
        if (key == 'x')
          'structured_json':
              '{"source":"material_page/00000000-0000-0000-0000-000000000001"}',
        'created_at': stamp,
        'updated_at': stamp,
      });
    }
    await repo.deleteMessage('d');
    final before = counted.selects;
    expect((await repo.firstUserMessage(id))?.id, 'z');
    expect((await repo.lastUserMessage(id))?.id, 'c');
    expect(counted.selects - before, 2, reason: '不为无关的回答查询页码');
    await repo.deleteMessage('z');
    expect((await repo.firstUserMessage(id))?.id, 'a');
    for (final key in ['a', 'b', 'c']) {
      await repo.deleteMessage(key);
    }
    expect(await repo.firstUserMessage(id), isNull);
    expect(await repo.lastUserMessage(id), isNull);
  });

  test('同一毫秒内单删的消息不随讨论恢复，其他端只有墓碑时不能恢复空讨论', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repo = ConversationRepository(db, clock: () => DateTime.utc(2026));
    final id = await repo.create();
    final removed = await repo.append(
      id,
      role: MessageRole.user,
      content: '单删',
    );
    await repo.append(id, role: MessageRole.assistant, content: '保留');
    await repo.deleteMessage(removed.id);
    await repo.delete(id);
    await db.execute('DELETE FROM sync_outbox');
    expect(await repo.restore(id), isTrue);
    expect((await repo.messages(id)).single.content, '保留');
    final removedRow = (await db.rawQuery(
      'SELECT deleted_at FROM message WHERE id = ?',
      [removed.id],
    )).single;
    expect(removedRow['deleted_at'], isNotNull, reason: '先单独删除的消息不随讨论恢复');
    expect(await db.rawQuery('SELECT * FROM sync_outbox'), hasLength(2));
    await repo.delete(id);
    await db.execute('DELETE FROM message WHERE conversation_id=?', [id]);
    expect(await repo.restore(id), isFalse);
    expect(await repo.byId(id), isNull);
    await db.execute('DELETE FROM app_meta WHERE key=?', [
      'conversation_delete:$id',
    ]);
    expect(await repo.restore(id), isFalse);
    expect(await repo.byId(id), isNull);
  });

  test('另一端的会话与消息只有墓碑时不显示空会话，也不能恢复', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repo = ConversationRepository(
      db,
      clock: () => DateTime.utc(2026, 12, 16, 9),
    );
    const conversationId = 'conversation-tombstone';
    const messageId = 'message-tombstone';
    const deletedAt = '2026-12-16T09:00:00.000Z';
    await insertRow(db, 'conversation', {
      'id': conversationId,
      'title': '',
      'created_at': deletedAt,
      'updated_at': deletedAt,
      'deleted_at': deletedAt,
    });
    await insertRow(db, 'message', {
      'id': messageId,
      'conversation_id': conversationId,
      'role': 'user',
      'content': '',
      'created_at': deletedAt,
      'updated_at': deletedAt,
      'deleted_at': deletedAt,
    });

    expect(await repo.list(), isEmpty, reason: '墓碑会话不进入记录列表');
    expect(await repo.byId(conversationId), isNull);
    expect(await repo.messages(conversationId), isEmpty);
    expect(await repo.restore(conversationId), isFalse, reason: '本机没有删除清单');
    expect(
      (await db.rawQuery('SELECT deleted_at FROM conversation WHERE id = ?', [
        conversationId,
      ])).single['deleted_at'],
      isNotNull,
      reason: '失败之后会话保持删除状态，不出现空会话',
    );
    expect(
      (await db.rawQuery('SELECT deleted_at FROM message WHERE id = ?', [
        messageId,
      ])).single['deleted_at'],
      isNotNull,
    );
  });

  test('历史消息翻页保留软删游标的位置，同一毫秒按编号继续取更早消息', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repo = ConversationRepository(db);
    final id = await repo.create();
    final other = await repo.create();
    for (final key in ['c', 'a', 'd', 'b', 'z', 'other']) {
      final stamp = formatDateTime(
        DateTime.utc(2026, 1, 1, key == 'z' ? 8 : 9),
      );
      await insertRow(db, 'message', {
        'id': key,
        'conversation_id': key == 'other' ? other : id,
        'role': 'user',
        'content': key,
        'created_at': stamp,
        'updated_at': stamp,
      });
    }

    final first = await repo.historyPage(id, limit: 2);
    expect(first.messages.map((m) => m.id), ['c', 'd']);
    expect(first.hasOlder, isTrue);
    final located = await repo.historyPage(id, throughMessageId: 'b', limit: 2);
    expect(located.messages.map((m) => m.id), ['z', 'a', 'b', 'c', 'd']);
    expect(located.hasOlder, isFalse);
    final anchor = first.messages.first.id;
    await repo.deleteMessage(anchor);
    expect(await repo.messageById(anchor), isNull);
    for (final invalid in [anchor, 'other', 'missing']) {
      final page = await repo.historyPage(
        id,
        throughMessageId: invalid,
        limit: 2,
      );
      expect(page.messages.map((m) => m.id), ['b', 'd']);
      expect(page.hasOlder, isTrue);
    }
    final next = await repo.historyPage(id, beforeMessageId: anchor, limit: 2);
    expect(next.messages.map((m) => m.id), ['a', 'b']);
    expect(next.hasOlder, isTrue);
    final last = await repo.historyPage(
      id,
      beforeMessageId: next.messages.first.id,
      limit: 2,
    );
    expect(last.messages.single.id, 'z');
    expect(last.hasOlder, isFalse);

    for (final invalid in ['missing', 'other']) {
      final page = await repo.historyPage(
        id,
        beforeMessageId: invalid,
        limit: 2,
      );
      expect(page.messages, isEmpty, reason: '无效或其他讨论的游标不能重放消息');
      expect(page.hasOlder, isFalse);
    }
  });

  test('记录列表按页读取，翻页不重复也不漏行', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var now = DateTime(2026, 11, 10, 9);
    final conversations = ConversationRepository(db, clock: () => now);
    final ids = <String>[];
    for (var index = 0; index < 5; index++) {
      now = DateTime(2026, 11, 10, 9, index);
      final id = await conversations.create(title: '第 $index 条');
      await conversations.append(
        id,
        role: MessageRole.user,
        content: '问题 $index',
      );
      ids.add(id);
    }

    final first = await conversations.list(limit: 2);
    final second = await conversations.list(
      limit: 2,
      after: _cursorAfter(first.last),
    );

    expect(first.map((record) => record.id), ids.reversed.take(2));
    expect(second.map((record) => record.id), ids.reversed.skip(2).take(2));
    expect(
      first
          .map((record) => record.id)
          .toSet()
          .intersection(second.map((record) => record.id).toSet()),
      isEmpty,
    );
  });

  test('翻页期间有新写入排到前面时，游标仍从原位置继续，不跳行', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var now = DateTime(2026, 11, 10, 9);
    final conversations = ConversationRepository(db, clock: () => now);
    final ids = <String>[];
    for (var index = 0; index < 4; index++) {
      now = DateTime(2026, 11, 10, 9, index);
      final id = await conversations.create(title: '第 $index 条');
      ids.add(id);
    }

    final first = await conversations.list(limit: 2);
    // 翻页期间写入一条新的记录，它会排到第一页之前。
    now = DateTime(2026, 11, 10, 10);
    final newer = await conversations.create(title: '刚写入的一条');

    final rest = await conversations.list(
      limit: 10,
      after: _cursorAfter(first.last),
    );
    expect(
      rest.map((record) => record.id),
      ids.reversed.skip(2),
      reason: '新写入的行不影响游标之后的内容，也不跳过原来的第三、四条',
    );
    expect(rest.map((record) => record.id), isNot(contains(newer)));
  });

  test('继续入口的候选只读前几条，刚追加消息的讨论排在最前', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var now = DateTime(2026, 11, 10, 9);
    final conversations = ConversationRepository(db, clock: () => now);

    final ids = <String>[];
    for (var index = 0; index < 6; index++) {
      now = DateTime(2026, 11, 10, 9, index);
      final id = await conversations.create(title: '第 $index 条');
      await conversations.append(
        id,
        role: MessageRole.user,
        content: '问题 $index',
      );
      ids.add(id);
    }
    now = DateTime(2026, 11, 10, 12);
    await conversations.append(
      ids.first,
      role: MessageRole.assistant,
      content: '补充提示',
    );

    final recent = await conversations.recentlyActive(limit: 2);

    expect(recent.map((record) => record.id), [ids.first, ids.last]);
  });

  test('继续入口按最后消息时间取候选，只更新时间的旧讨论不会顶到前面', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var now = DateTime(2026, 11, 10, 9);
    final conversations = ConversationRepository(db, clock: () => now);
    final older = await conversations.create(title: '旧讨论');
    await conversations.append(older, role: MessageRole.user, content: '旧消息');
    now = DateTime(2026, 11, 10, 10);
    final newer = await conversations.create(title: '新讨论');
    await conversations.append(newer, role: MessageRole.user, content: '新消息');

    // 只改更新时间、没有新消息的旧讨论，不应挤掉最后消息更新的讨论。
    now = DateTime(2026, 11, 10, 11);
    await conversations.touch(older);

    final recent = await conversations.recentlyActive(limit: 1);
    expect(recent.single.id, newer);
  });

  test('求助线程不进入讨论列表与继续入口候选', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var now = DateTime(2026, 11, 10, 9);
    final conversations = ConversationRepository(db, clock: () => now);
    final questionId = await QuestionRepository(
      db,
      clock: () => now,
    ).create(stem: '求助线程对应的题目');
    final attempt = await AttemptRepository(
      db,
      clock: () => now,
    ).ensureOpen(questionId);
    final free = await conversations.create(title: '自由讨论');
    await conversations.append(
      free,
      role: MessageRole.user,
      content: '自由讨论的问题',
    );
    // 求助线程的最后消息更晚，不过滤时会挤到列表与首屏前面。
    now = DateTime(2026, 11, 10, 10);
    final help = await conversations.create(
      title: '这次作答的求助',
      attemptId: attempt.id,
    );
    await conversations.append(
      help,
      role: MessageRole.user,
      content: '帮我看一下这道题',
    );

    expect((await conversations.list()).map((record) => record.id), [free]);
    expect(
      (await conversations.recentlyActive(limit: 5)).map((record) => record.id),
      [free],
      reason: '首屏最近讨论只列自由讨论',
    );
    // 按编号读取不受影响：题目页仍能打开这次作答的求助线程。
    expect((await conversations.byId(help))!.attemptId, attempt.id);
  });
}

({String updatedAt, String id}) _cursorAfter(ConversationRecord record) => (
  updatedAt: formatDateTime(record.updatedAt ?? DateTime(1970)),
  id: record.id,
);

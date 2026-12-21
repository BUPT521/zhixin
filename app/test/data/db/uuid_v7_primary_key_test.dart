import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/drift/tables.dart' show syncedTableNames;
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';
import 'package:zhixin/domain/rules/uuid_v7.dart';

import '../../support/test_db.dart';

DateTime _fixedClock() => DateTime.utc(2026, 11, 16, 9);

final RegExp _uuidV7Text = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

String _timePrefix(String id) => '${id.substring(0, 8)}${id.substring(9, 13)}';

int _timeStamp(String id) => int.parse(_timePrefix(id), radix: 16);

void _expectUuidV7(String id) {
  expect(_uuidV7Text.hasMatch(id), isTrue, reason: '不是 UUIDv7 文本：$id');
  expect(id, id.toLowerCase(), reason: '主键统一用小写十六进制');
  expect(id[14], '7', reason: '第 7 字节高 4 位是版本号');
  expect('89ab'.contains(id[19]), isTrue, reason: '变体位应当落在 RFC 9562 的 10xx');
}

void main() {
  test('主键是 36 位小写 UUIDv7，时间前缀取写入时刻', () {
    for (var i = 0; i < 200; i++) {
      _expectUuidV7(newUuidV7());
    }

    final at = DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch + 1000,
    );
    final id = newUuidV7(now: at);
    _expectUuidV7(id);
    expect(_timeStamp(id), at.millisecondsSinceEpoch);
  });

  test('同一毫秒内按写入顺序递增，序号用完借用下一毫秒也不回退', () {
    final at = DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch + 2000,
    );
    final ids = [for (var i = 0; i < 5000; i++) newUuidV7(now: at)];

    expect(ids.toSet().length, ids.length, reason: '同一毫秒内生成的主键不重复');
    for (var i = 1; i < ids.length; i++) {
      expect(
        ids[i].compareTo(ids[i - 1]),
        greaterThan(0),
        reason: '第 $i 个主键没有排在前一个之后',
      );
    }
    expect(_timeStamp(ids.first), at.millisecondsSinceEpoch);
    expect(_timeStamp(ids[4095]), at.millisecondsSinceEpoch);
    expect(_timeStamp(ids[4096]), at.millisecondsSinceEpoch + 1);

    final rolledBack = newUuidV7(
      now: DateTime.fromMillisecondsSinceEpoch(
        at.millisecondsSinceEpoch - 60000,
      ),
    );
    expect(_timeStamp(rolledBack), _timeStamp(ids.last));
    expect(rolledBack.compareTo(ids.last), greaterThan(0));
  });

  test('11 张同步业务表的主键与外键都是文本', () async {
    final db = await openTestDb();
    addTearDown(db.close);

    final syncTables = syncedTableNames.toSet();
    expect(syncTables, hasLength(11));

    final columnTypes = <String, Map<String, String>>{};
    for (final table in syncTables) {
      final info = await db.rawQuery('PRAGMA table_info("$table")');
      columnTypes[table] = {
        for (final row in info)
          '${row['name']}': '${row['type']}'.toUpperCase(),
      };
      final primary = info.where((row) => (row['pk']! as int) > 0).toList();
      expect(primary, hasLength(1), reason: '$table 是单列主键');
      expect('${primary.single['type']}'.toUpperCase(), 'TEXT');
    }

    Future<String> primaryKeyType(String table) async {
      final info = await db.rawQuery('PRAGMA table_info("$table")');
      final primary = info.where((row) => (row['pk']! as int) > 0).toList();
      expect(primary, hasLength(1), reason: '$table 是单列主键');
      return '${primary.single['type']}'.toUpperCase();
    }

    for (final table in syncTables) {
      final fks = await db.rawQuery('PRAGMA foreign_key_list("$table")');
      for (final fk in fks) {
        final column = '${fk['from']}';
        expect(columnTypes[table]![column], 'TEXT');
        expect(await primaryKeyType('${fk['table']}'), 'TEXT');
      }
    }

    final meta = await db.rawQuery('PRAGMA table_info("app_meta")');
    expect(
      '${meta.firstWhere((row) => (row['pk']! as int) > 0)['type']}'
          .toUpperCase(),
      'TEXT',
    );
  });

  test('仓库写入为 9 张业务表生成 UUID 主键并登记 sync_outbox', () async {
    final rig = await openTestRig(clock: _fixedClock);
    addTearDown(rig.close);

    final tasks = TaskRepository(rig.db, clock: _fixedClock);
    final materials = MaterialRepository(rig.db, clock: _fixedClock);
    final conversations = ConversationRepository(rig.db, clock: _fixedClock);
    final questions = QuestionRepository(rig.db, clock: _fixedClock);
    final attempts = AttemptRepository(rig.db, clock: _fixedClock);
    final memories = MemoryRepository(rig.db, clock: _fixedClock);

    final goalId = await tasks.createGoal(title: '线代复习');
    final materialId = await materials.create(
      title: '概率论讲义',
      kind: MaterialSourceKind.pdf,
      goalId: goalId,
    );
    final pageId = await materials.addPage(
      materialId: materialId,
      pageNo: 1,
      content: '条件概率是已知一个事件发生时另一个事件发生的概率。',
    );
    final conversationId = await conversations.create(
      title: '条件概率',
      goalId: goalId,
      materialId: materialId,
    );
    final questionId = await questions.create(
      goalId: goalId,
      originLink: ZhixinLink.conversation(conversationId),
      materialId: materialId,
      pageNo: 1,
      stem: '求 P(A|B)',
      tags: const ['条件概率'],
    );
    final attempt = await attempts.ensureOpen(questionId);
    final message = await conversations.append(
      conversationId,
      role: MessageRole.user,
      content: '为什么条件概率要除以条件事件发生的概率？',
    );
    final itemId = await tasks.createItem(
      title: '整理笔记',
      questionId: questionId,
      startAt: DateTime.utc(2026, 11, 17),
    );
    final memoryId = await memories.create(
      content: '先给提示，再看完整解答',
      link: ZhixinLink.conversation(conversationId),
    );

    final ids = <String, String>{
      'tag': goalId,
      'material': materialId,
      'material_page': pageId,
      'question': questionId,
      'attempt': attempt.id,
      'conversation': conversationId,
      'message': message.id,
      'plan_item': itemId,
      'memory': memoryId,
    };
    expect(
      ids.keys.toSet(),
      syncedTableNames.toSet().difference({'setting', 'link'}),
    );
    expect(ids.values.toSet(), hasLength(9));

    for (final entry in ids.entries) {
      if (entry.key == 'material_page') {
        expect(entry.value[14], '5', reason: '材料页主键由材料编号与页码推出');
      } else if (entry.key == 'tag') {
        expect(entry.value[14], '5', reason: '标签主键由规范化名称推出 UUIDv5（清单 B5）');
      } else {
        _expectUuidV7(entry.value);
      }
      final rows = await selectRows(
        rig.raw,
        entry.key,
        where: 'id = ?',
        whereArgs: [entry.value],
      );
      expect(rows, hasLength(1));

      final outbox = await selectRows(
        rig.raw,
        'sync_outbox',
        where: 'table_name = ? AND row_id = ?',
        whereArgs: [entry.key, entry.value],
      );
      expect(outbox, hasLength(1), reason: '${entry.key} 写入后应当登记到 sync_outbox');
    }

    final linkRows = await selectRows(rig.raw, 'link');
    expect(linkRows, isNotEmpty);
    for (final row in linkRows) {
      expect('${row['id']}'[14], '5', reason: '关联主键由五元组推出 UUIDv5');
    }
  });

  test('同一 WriteTransactions 内的父子行写入按同一事务提交且外键一致', () async {
    final rig = await openTestRig(clock: _fixedClock);
    addTearDown(rig.close);

    final tasks = TaskRepository(rig.db, clock: _fixedClock);
    final conversations = ConversationRepository(rig.db, clock: _fixedClock);
    final questions = QuestionRepository(rig.db, clock: _fixedClock);
    final attempts = AttemptRepository(rig.db, clock: _fixedClock);

    final written = await rig.transactions.run((txn) async {
      final goalId = await tasks.createGoal(title: '线代复习', transaction: txn);
      final conversationId = await conversations.create(
        title: '条件概率',
        goalId: goalId,
        transaction: txn,
      );
      final questionId = await questions.create(
        goalId: goalId,
        conversationId: conversationId,
        stem: '推导贝叶斯公式',
        transaction: txn,
      );
      final attempt = await attempts.ensureOpen(questionId, transaction: txn);
      final message = await conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '分母为什么可以展开成全概率公式？',
        transaction: txn,
      );
      final itemId = await tasks.createItem(
        title: '整理笔记',
        questionId: questionId,
        startAt: DateTime.utc(2026, 11, 18),
        transaction: txn,
      );
      return (
        goalId: goalId,
        itemId: itemId,
        conversationId: conversationId,
        questionId: questionId,
        messageId: message.id,
        attemptId: attempt.id,
      );
    });

    final itemRow = (await selectRows(
      rig.raw,
      'plan_item',
      where: 'id = ?',
      whereArgs: [written.itemId],
    )).single;
    final itemLink = (await selectRows(
      rig.raw,
      'link',
      where:
          "source_table = 'plan_item' AND source_id = ? AND kind = 'about' "
          'AND deleted_at IS NULL',
      whereArgs: [written.itemId],
    )).single;
    expect(itemLink['target_table'], 'question');
    expect(itemLink['target_id'], written.questionId);
    expect(itemRow['title'], '整理笔记');
    expect(itemRow['status'], 'todo');
    expect(itemRow['start_at'], '2026-11-18T00:00:00.000Z');

    final attemptRow = (await selectRows(
      rig.raw,
      'attempt',
      where: 'id = ?',
      whereArgs: [written.attemptId],
    )).single;
    expect(attemptRow['question_id'], written.questionId);
    expect(attemptRow['used_hint'], 0);

    final goalLink = (await selectRows(
      rig.raw,
      'link',
      where:
          "source_table = 'question' AND source_id = ? AND kind = 'tag' "
          'AND deleted_at IS NULL',
      whereArgs: [written.questionId],
    )).single;
    expect(goalLink['target_table'], 'tag');
    expect(goalLink['target_id'], written.goalId);
    final originLink = (await selectRows(
      rig.raw,
      'link',
      where:
          "source_table = 'question' AND source_id = ? AND kind = 'origin' "
          'AND deleted_at IS NULL',
      whereArgs: [written.questionId],
    )).single;
    expect(originLink['target_table'], 'conversation');
    expect(originLink['target_id'], written.conversationId);

    final messageRow = (await selectRows(
      rig.raw,
      'message',
      where: 'id = ?',
      whereArgs: [written.messageId],
    )).single;
    expect(messageRow['conversation_id'], written.conversationId);
  });
}

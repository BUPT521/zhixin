import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/revision_actions.dart';
import 'package:zhixin/data/revisions/revision_engine.dart';

import '../support/test_db.dart';

import 'package:zhixin/data/db/sql.dart';

void main() {
  var memorySeq = 0;

  Future<int> addMemory(TestRig rig, String content) async {
    await insertRow(rig.db, 'memory', {
      'id': 'memory-${++memorySeq}',
      'kind': 'semantic',
      'content': content,
      'source_kind': 'user',
      'status': 'active',
      'created_at': '2026-11-10T09:00:00',
      'updated_at': '2026-11-10T09:00:00',
    });
    return rig.engine.headId(rig.raw);
  }

  Future<String> openConversation(TestRig rig) async {
    const conversationId = 'conv-1';
    await insertRow(rig.db, 'conversation', {
      'id': conversationId,
      'title': '回执',
      'entry_kind': 'text',
      'created_at': '2026-11-10T09:00:00',
      'updated_at': '2026-11-10T09:00:00',
    });
    await insertRow(rig.db, 'message', {
      'id': 'msg-1',
      'conversation_id': conversationId,
      'role': 'assistant',
      'content': '回答',
      'structured_json': '{}',
      'created_at': '2026-11-10T09:00:00',
    });
    return 'msg-1';
  }

  Future<Map<String, Object?>> readStructured(
    TestRig rig,
    String messageId,
  ) async {
    final rows = await selectRows(
      rig.raw,
      'message',
      columns: ['structured_json'],
      where: 'id = ?',
      whereArgs: [messageId],
    );
    return jsonDecode(rows.single['structured_json']! as String)
        as Map<String, Object?>;
  }

  test('裁剪删掉旧提交后，消息里指向它的回执一并清理', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(engine: RevisionEngine(clock: clock.call));
    addTearDown(rig.close);
    final messageId = await openConversation(rig);
    final oldCommit = await addMemory(rig, '旧记忆');
    // 再往后推 20 天：旧提交落在最近 14 天之外，后来的提交都在窗口里。
    clock.advance(const Duration(days: 20));
    for (var index = 0; index < 4; index++) {
      await addMemory(rig, '后续 $index');
    }
    final keptCommit = await addMemory(rig, '保留记忆');
    await updateRow(
      rig.db,
      'message',
      {
        'structured_json': jsonEncode({
          'operations': [
            {'commit_id': oldCommit, 'text': '已添加安排：旧'},
            {'commit_id': keptCommit, 'text': '已添加安排：保留'},
          ],
          'memory_items': [
            {
              'id': 'old',
              'kind': 'semantic',
              'content': '旧记忆',
              'source': 'user',
              'status': 'accepted',
              'commit_id': oldCommit,
            },
            {
              'id': 'kept',
              'kind': 'semantic',
              'content': '保留记忆',
              'source': 'user',
              'status': 'accepted',
              'commit_id': keptCommit,
            },
          ],
        }),
      },
      where: 'id = ?',
      whereArgs: [messageId],
    );

    final result = await rig.revisions.prune(maxBytes: 1);
    expect(result.removedCommits, greaterThan(0));

    final structured = await readStructured(rig, messageId);
    final operations = structured['operations']! as List;
    expect(operations, hasLength(1));
    expect((operations.single as Map)['commit_id'], keptCommit);
    final items = structured['memory_items']! as List;
    final oldItem = items.firstWhere((item) => (item as Map)['id'] == 'old');
    expect((oldItem as Map).containsKey('commit_id'), isFalse);
    final keptItem = items.firstWhere((item) => (item as Map)['id'] == 'kept');
    expect((keptItem as Map)['commit_id'], keptCommit);

    // 清理回执本身是一条普通提交，可以在历史里看到，但不能反向撤销。
    final head = await rig.engine.headId(rig.raw);
    final headCommit = await rig.engine.commitById(rig.raw, head);
    expect(headCommit!.action, clearDeadReceiptsAction);
    final reasons = await rig.revisions.undoBlockReasons([headCommit]);
    expect(reasons[head], contains('清理回执'));
    final undone = await rig.revisions.undoCommit(head);
    expect(undone.applied, isFalse);
  });

  test('清理历史后消息里的回执编号全部去掉，数据仍可重建', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final messageId = await openConversation(rig);
    final commitId = await addMemory(rig, '一条记忆');
    await updateRow(
      rig.db,
      'message',
      {
        'structured_json': jsonEncode({
          'operations': [
            {'commit_id': commitId, 'text': '已添加安排：记忆'},
          ],
          'memory_items': [
            {
              'id': 'memory',
              'kind': 'semantic',
              'content': '一条记忆',
              'source': 'user',
              'status': 'accepted',
              'commit_id': commitId,
            },
          ],
        }),
      },
      where: 'id = ?',
      whereArgs: [messageId],
    );

    await rig.revisions.clearHistory();

    final structured = await readStructured(rig, messageId);
    expect(structured['operations'], isNull);
    final items = structured['memory_items']! as List;
    expect((items.single as Map).containsKey('commit_id'), isFalse);
    expect((items.single as Map)['status'], 'accepted');

    final head = await rig.engine.headId(rig.raw);
    final headCommit = await rig.engine.commitById(rig.raw, head);
    expect(headCommit!.action, clearDeadReceiptsAction);
    final projection = await rig.engine.projectionAt(rig.raw, head);
    final row = projection['message']![messageId]!;
    expect(
      row['structured_json']!.value,
      await _structuredText(rig, messageId),
    );
    expect(
      await rig.engine.commitById(rig.raw, headCommit.parentId!),
      isNotNull,
    );
  });

  test('回执清理失败不把已完成的裁剪报成失败，结果标出待重试', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(engine: RevisionEngine(clock: clock.call));
    addTearDown(rig.close);
    final messageId = await openConversation(rig);
    final oldCommit = await addMemory(rig, '旧记忆');
    clock.advance(const Duration(days: 20));
    await addMemory(rig, '保留记忆');
    await updateRow(
      rig.db,
      'message',
      {
        'structured_json': jsonEncode({
          'operations': [
            {'commit_id': oldCommit, 'text': '已添加安排：旧'},
          ],
        }),
      },
      where: 'id = ?',
      whereArgs: [messageId],
    );
    await rig.raw.execute('''
      CREATE TRIGGER fail_receipt_cleanup BEFORE UPDATE ON message
      BEGIN
        SELECT RAISE(ABORT, '回执清理失败');
      END;
    ''');

    final result = await rig.revisions.prune(maxBytes: 1);
    expect(result.removedCommits, greaterThan(0), reason: '历史已经删掉');
    expect(result.receiptsPending, isTrue, reason: '回执没有清理完，留给下次');
    final structured = await readStructured(rig, messageId);
    expect(structured['operations']! as List, hasLength(1));

    await rig.raw.execute('DROP TRIGGER fail_receipt_cleanup');
    final retried = await rig.revisions.prune(maxBytes: 1);
    expect(retried.receiptsPending, isFalse);
    final rows = await selectRows(
      rig.raw,
      'message',
      columns: ['structured_json'],
      where: 'id = ?',
      whereArgs: [messageId],
    );
    expect(rows.single['structured_json'], isNull, reason: '唯一一条回执去掉之后结构化补充为空');
  });

  test('没有失效回执时清理历史不额外形成提交', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    await openConversation(rig);

    await rig.revisions.clearHistory();

    final commits = await selectRows(rig.raw, 'revision_commit');
    expect(commits, hasLength(1));
    expect(commits.single['action'], '清理后保留');
    // 变更条数不存列，读取时现数：清理之后这条基线没有明细。
    final baseline = await rig.engine.commitById(
      rig.raw,
      commits.single['id']! as int,
    );
    expect(baseline!.changeCount, 0);
  });
}

Future<String> _structuredText(TestRig rig, String messageId) async {
  final rows = await selectRows(
    rig.raw,
    'message',
    columns: ['structured_json'],
    where: 'id = ?',
    whereArgs: [messageId],
  );
  return rows.single['structured_json']! as String;
}

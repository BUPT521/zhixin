import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/db/undo_changes.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';

import '../support/counting_database.dart';
import '../support/test_db.dart';

class _SnapshotDatabase extends CountingDatabase {
  _SnapshotDatabase(super.inner);

  final columns = <Set<String>>[];

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    final rows = await super.rawQuery(sql, arguments);
    for (final row in rows) {
      if (row['id'] == 'example-tag') columns.add(row.keys.toSet());
    }
    return rows;
  }
}

void main() {
  test('撤销等待写事务时换库，不再读取新库的回执', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    var epoch = 1;
    final undo = UndoService(
      receipts: ActionReceiptRepository(rig.db),
      transactions: rig.transactions,
      databaseEpoch: () => epoch,
    );
    final pending = undo.undoReceipt('old-receipt');
    epoch++;
    await expectLater(
      pending,
      throwsA(
        isA<UserFailure>().having(
          (error) => error.message,
          'message',
          contains('本机数据已更换'),
        ),
      ),
    );
  });

  test('只改置顶时，撤销快照的两次查询均不读取标签正文', () async {
    final db = _SnapshotDatabase(await openTestDb());
    addTearDown(db.close);
    final txn = WriteTransaction(
      db,
      changedTables: {},
      now: DateTime.utc(2026),
    );
    await txn.insertValues('tag', {'id': 'example-tag', 'name': '示例标签'});
    final undo = UndoChanges(txn);
    await undo.capture('tag', 'example-tag', only: {'is_pinned'});
    await txn.updateValues('tag', 'example-tag', {'is_pinned': 1});
    final payload = jsonDecode(await undo.encode()) as Map;
    const expected = {'id', 'updated_at', 'is_pinned'};
    expect(db.columns, [expected, expected]);
    expect(await UndoChanges.restore(txn, payload['changes']), isEmpty);
    final row = (await selectRows(db, 'tag')).single;
    expect(row['is_pinned'], 0);
    expect(row['name'], '示例标签');
  });

  test('登记回执默认保留 72 小时', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final now = DateTime.utc(2026, 12, 16, 9);
    final receipts = ActionReceiptRepository(rig.db, clock: () => now);

    final id = await receipts.create(
      actionKind: 'create_goal',
      summary: '新建标签',
      undoPayloadJson: jsonEncode({'table': 'tag', 'row_id': 'goal-1'}),
    );

    final row = (await selectRows(
      rig.raw,
      'action_receipt',
      where: 'id = ?',
      whereArgs: [id],
    )).single;
    final expiry = DateTime.parse(row['expires_at']! as String).toUtc();
    expect(expiry.difference(now), const Duration(hours: 72));
    final receipt = (await receipts.byId(id))!;
    expect(receipt.isExpiredAt(now.add(const Duration(hours: 71))), isFalse);
    expect(receipt.isExpiredAt(now.add(const Duration(hours: 73))), isTrue);
  });

  test('同一条回执被同时撤销时只应用一次，第二次返回已撤销说明', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    await insertRow(rig.raw, 'tag', {
      'id': 'goal-1',
      'name': '撤销标签',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    final before = (await selectRows(
      rig.raw,
      'tag',
      where: 'id = ?',
      whereArgs: ['goal-1'],
    )).single;
    await updateRow(
      rig.raw,
      'tag',
      {'name': '改名之后', 'updated_at': '2026-12-16 09:30:00'},
      where: 'id = ?',
      whereArgs: ['goal-1'],
    );
    final after = (await selectRows(
      rig.raw,
      'tag',
      where: 'id = ?',
      whereArgs: ['goal-1'],
    )).single;
    await insertRow(rig.raw, 'action_receipt', {
      'id': 'receipt-1',
      'action_kind': 'rename_goal',
      'summary': '改名标签',
      'undo_payload_json': jsonEncode({
        'version': 2,
        'changes': [
          {
            'table': 'tag',
            'id': 'goal-1',
            'before': before,
            'after': after,
            'references': <String>[],
          },
        ],
      }),
      'created_at': '2026-12-16 09:00:00',
      'expires_at': '2026-12-17 09:00:00',
    });
    final clock = DateTime.utc(2026, 12, 16, 10);
    final undo = UndoService(
      receipts: ActionReceiptRepository(rig.db, clock: () => clock),
      transactions: rig.transactions,
      clock: () => clock,
    );

    final results = await Future.wait([
      undo.undoReceipt('receipt-1'),
      undo.undoReceipt('receipt-1'),
    ]);

    expect(results.map((result) => result.message).toSet(), {
      '已撤销：改名标签',
      '这次操作已经撤销过了',
    });
    final goal = (await selectRows(
      rig.raw,
      'tag',
      where: 'id = ?',
      whereArgs: ['goal-1'],
    )).single;
    expect(goal['name'], '撤销标签');
    final receipt = (await selectRows(
      rig.raw,
      'action_receipt',
      where: 'id = ?',
      whereArgs: ['receipt-1'],
    )).single;
    expect(receipt['reverted_at'], isNotNull);
  });

  test('提交作答后同步回写等价的本地时间文本仍可撤销', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    const questionId = 'question-undo-1';
    const attemptId = 'attempt-undo-1';
    await insertRow(rig.raw, 'question', {
      'id': questionId,
      'stem': '若 f(x)=x^2+1，求 f(2) 的值。',
      'mastery': 'vague',
      'interval_days': 1,
      'next_review_at': '2026-12-19T17:18:01.060Z',
      'created_at': '2026-12-18T17:07:55.969Z',
      'updated_at': '2026-12-18T18:54:25.820Z',
    });
    await insertRow(rig.raw, 'attempt', {
      'id': attemptId,
      'question_id': questionId,
      'answer_text': '2+1=3',
      'is_correct': 0,
      'grading_json': '{"result":"wrong"}',
      'created_at': '2026-12-18T18:50:43.338Z',
      'updated_at': '2026-12-18T18:56:18.064Z',
    });
    final beforeQuestion = (await selectRows(
      rig.raw,
      'question',
      where: 'id = ?',
      whereArgs: [questionId],
    )).single;
    final beforeAttempt = (await selectRows(
      rig.raw,
      'attempt',
      where: 'id = ?',
      whereArgs: [attemptId],
    )).single;

    // 与确认错误作答相同：提交清除草稿并更新掌握度、复习日期与计数。
    await updateRow(
      rig.raw,
      'question',
      {
        'mastery': 'unmastered',
        'next_review_at': '2026-12-19T19:01:35.398Z',
        'updated_at': '2026-12-18T19:01:35.411Z',
      },
      where: 'id = ?',
      whereArgs: [questionId],
    );
    await updateRow(
      rig.raw,
      'attempt',
      {
        'answer_text': '2+1=3',
        'submitted_at': '2026-12-18T19:01:35.411Z',
        'updated_at': '2026-12-18T19:01:35.411Z',
      },
      where: 'id = ?',
      whereArgs: [attemptId],
    );
    final afterQuestion = (await selectRows(
      rig.raw,
      'question',
      where: 'id = ?',
      whereArgs: [questionId],
    )).single;
    final afterAttempt = (await selectRows(
      rig.raw,
      'attempt',
      where: 'id = ?',
      whereArgs: [attemptId],
    )).single;

    // 同步回写把两行同一时刻的 updated_at 规范成本机时区文本；撤销快照记录的是 UTC。
    for (final table in ['question', 'attempt']) {
      await updateRow(
        rig.raw,
        table,
        {'updated_at': '2026-12-19T03:01:35.411+08:00'},
        where: 'updated_at = ?',
        whereArgs: ['2026-12-18T19:01:35.411Z'],
      );
    }
    await insertRow(rig.raw, 'action_receipt', {
      'id': 'receipt-submit-1',
      'action_kind': 'submit_attempt',
      'summary': '提交作答（未掌握）',
      'undo_payload_json': jsonEncode({
        'version': 2,
        'changes': [
          {
            'table': 'question',
            'id': questionId,
            'before': beforeQuestion,
            'after': afterQuestion,
            'references': <String>['attempt/$attemptId'],
          },
          {
            'table': 'attempt',
            'id': attemptId,
            'before': beforeAttempt,
            'after': afterAttempt,
            'references': <String>[],
          },
        ],
      }),
      'created_at': '2026-12-18T19:01:35.411Z',
      'expires_at': '2026-12-19T19:01:35.411Z',
    });
    final clock = DateTime.utc(2026, 12, 18, 19, 2);
    final undo = UndoService(
      receipts: ActionReceiptRepository(rig.db, clock: () => clock),
      transactions: rig.transactions,
      clock: () => clock,
    );

    final result = await undo.undoReceipt('receipt-submit-1');

    expect(result.message, '已撤销：提交作答（未掌握）');
    final question = (await selectRows(
      rig.raw,
      'question',
      where: 'id = ?',
      whereArgs: [questionId],
    )).single;
    expect(question['mastery'], 'vague');
    expect(question['next_review_at'], '2026-12-19T17:18:01.060Z');
    final attempt = (await selectRows(
      rig.raw,
      'attempt',
      where: 'id = ?',
      whereArgs: [attemptId],
    )).single;
    expect(attempt['answer_text'], '2+1=3');
    expect(attempt['submitted_at'], isNull);
    final receipt = (await selectRows(
      rig.raw,
      'action_receipt',
      where: 'id = ?',
      whereArgs: ['receipt-submit-1'],
    )).single;
    expect(receipt['reverted_at'], isNotNull);
  });
}

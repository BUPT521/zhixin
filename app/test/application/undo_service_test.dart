import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';

import '../support/test_db.dart';

void main() {
  test('同一条回执被同时撤销时只应用一次，第二次返回已撤销说明', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    await insertRow(rig.raw, 'learning_goal', {
      'id': 'goal-1',
      'title': '撤销目标',
      'status': 'active',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    await insertRow(rig.raw, 'action_receipt', {
      'id': 'receipt-1',
      'action_kind': 'create_goal',
      'summary': '新建目标',
      'undo_payload_json': jsonEncode({
        'op': 'undo_create',
        'table': 'learning_goal',
        'row_id': 'goal-1',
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
      '已撤销：新建目标',
      '这次操作已经撤销过了',
    });
    final goal = (await selectRows(
      rig.raw,
      'learning_goal',
      where: 'id = ?',
      whereArgs: ['goal-1'],
    )).single;
    expect(goal['deleted_at'], isNotNull);
    final receipt = (await selectRows(
      rig.raw,
      'action_receipt',
      where: 'id = ?',
      whereArgs: ['receipt-1'],
    )).single;
    expect(receipt['reverted_at'], isNotNull);
  });
}

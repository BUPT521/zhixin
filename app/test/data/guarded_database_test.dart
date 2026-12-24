import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/db/write_transactions.dart';

import '../support/test_db.dart';

void main() {
  test('提交落库之后回调改到的表，空提交不回调', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final batches = <Set<String>>[];
    rig.db.onCommitted = batches.add;

    await insertRow(rig.db, 'tag', {
      'id': 'goal-committed',
      'name': '复习线代',
      'created_at': '2026-11-10T09:00:00',
      'updated_at': '2026-11-10T09:00:00',
    });
    expect(batches, hasLength(1));
    expect(batches.single, contains('tag'));

    // 没有净变化的命令不形成提交，也不回调。
    await rig.db.runWrite((txn, _) async {});
    expect(batches, hasLength(1));

    // 影响 0 行的直接 UPDATE 与 WriteTransaction 更新不登记 outbox、不触发提交回调。
    final writes = WriteTransactions(rig.db);
    await rig.db.execute(
      "UPDATE tag SET name = '不存在' WHERE id = 'missing-tag'",
    );
    await writes.run((txn) async {
      await txn.updateValues('tag', 'missing-tag', {'name': '不存在'});
      await txn.softDeleteValues('tag', 'missing-tag');
      await txn.restoreValues('tag', 'missing-tag');
    });
    expect(batches, hasLength(1));
    expect(await rig.db.rawQuery('SELECT * FROM sync_outbox'), isEmpty);
  });
}

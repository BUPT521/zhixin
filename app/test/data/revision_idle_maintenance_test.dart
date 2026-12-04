import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/revisions/revision_engine.dart';

import '../support/test_db.dart';

/// 只统计最外层的独占请求：写入一次、空闲维护一次，事务里再要独占不算新的。
class _CountingGate extends DatabaseGate {
  int topLevelExclusives = 0;

  @override
  Future<T> exclusive<T>(Future<T> Function() action) {
    if (!holdsExclusive) topLevelExclusives++;
    return super.exclusive(action);
  }
}

Future<void> _insertMemory(RawExecutor executor) =>
    insertRow(executor, 'memory', {
      'id': 'memory-1',
      'kind': 'semantic',
      'content': '一条记忆',
      'source_kind': 'user',
      'status': 'active',
      'created_at': '2026-11-10T09:00:00',
      'updated_at': '2026-11-10T09:00:00',
    });

void main() {
  test('写入之后的空闲维护再排一次独占区，不与下一条写入并发', () async {
    final gate = _CountingGate();
    final rig = await openTestRig(
      engine: RevisionEngine(idleCheckpointBytes: 1),
      gate: gate,
    );
    addTearDown(rig.close);

    await _insertMemory(rig.db);

    expect(
      gate.topLevelExclusives,
      greaterThanOrEqualTo(2),
      reason: '写入一次独占，空闲检查点再排一次独占',
    );
    expect(await selectRows(rig.raw, 'revision_checkpoint'), isNotEmpty);
  });

  test('空闲维护失败不影响写入，原因交给回调', () async {
    final failures = <String>[];
    final rig = await openTestRig(
      engine: RevisionEngine(
        idleCheckpointBytes: 1,
        onMaintenanceFailure: (error, stack, kind) => failures.add(kind),
      ),
    );
    addTearDown(rig.close);
    await rig.raw.execute('''
      CREATE TRIGGER fail_idle_checkpoint BEFORE INSERT ON revision_checkpoint
      BEGIN
        SELECT RAISE(ABORT, '检查点写入失败');
      END;
    ''');

    await _insertMemory(rig.db);

    expect(failures, contains('idle_checkpoint'));
    expect(await selectRows(rig.raw, 'memory'), hasLength(1), reason: '写入已经落库');
  });
}

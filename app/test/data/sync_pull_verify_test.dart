import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/sync_repository.dart';
import 'package:zhixin/domain/models/server_models.dart';

import '../support/test_db.dart';

const String _time = '2026-12-15T00:00:00.000Z';

SyncRowData _remoteTag(int seq, {String id = 'remote-tag'}) => SyncRowData(
  tableName: 'tag',
  rowId: id,
  updatedAt: _time,
  serverSeq: seq,
  payload: {
    'id': id,
    'name': '远端标签',
    'target_date': null,
    'is_pinned': 0,
    'created_at': _time,
    'updated_at': _time,
    'deleted_at': null,
  },
);

ServerSyncPullResult _finalPage(int generation, List<SyncRowData> rows) =>
    ServerSyncPullResult(
      head: rows.last.serverSeq,
      generation: generation,
      hasMore: false,
      resetRequired: false,
      rows: rows,
    );

void main() {
  test('追平 head 后核对引用：悬空外键与断头关联都记入冲突，游标照常推进', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final questions = QuestionRepository(db);
    final questionId = await questions.create(stem: '练习', tags: ['导数']);
    final link = (await db.rawQuery(
      "SELECT id, target_id FROM link WHERE source_id = ? AND target_table = 'tag'",
      [questionId],
    )).single;
    // 标签行被删掉、关联还在：这是两端独立写入可能留下的断头关联。
    await db.execute('DELETE FROM tag WHERE id = ?', [link['target_id']]);
    // 外键检查在页事务里关闭，这里也按同一条路径写入一条没有父材料的页。
    await db.withoutForeignKeys(
      () => db.execute(
        'INSERT INTO material_page '
        '(id, material_id, page_no, label, content, image_hashes_json, created_at, updated_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        ['orphan-page', 'missing-material', 1, '', '正文', '[]', _time, _time],
      ),
    );

    final repository = SyncRepository(db);
    final seq = await repository.applyPage(
      _finalPage(1, [_remoteTag(1)]),
      after: 0,
      generation: 1,
      checkIdentity: () {},
    );

    expect(seq, 1);
    expect(await repository.cursor(), (lastSeq: 1, generation: 1));
    expect((await repository.rowPayload('tag', 'remote-tag'))!['name'], '远端标签');
    final conflicts = await repository.conflicts();
    expect(conflicts.count, 2);
    expect(conflicts.items.map((item) => item.tableName).toSet(), {
      'material_page',
      'link',
    });
    expect(conflicts.items.map((item) => item.rowId).toSet(), {
      'orphan-page',
      link['id'],
    });
    for (final item in conflicts.items) {
      expect(item.reason, '引用的记录已不存在');
      expect(item.serverSeq, 1, reason: '引用问题记在追平的那一序号上');
    }
  });

  test('游标或世代对不上时整页拒绝，库里的记录与游标都不动', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repository = SyncRepository(db);
    await repository.acceptCloud(0, 1);

    Future<int> apply({required int after, required int generation}) =>
        repository.applyPage(
          _finalPage(generation, [_remoteTag(1)]),
          after: after,
          generation: generation,
          checkIdentity: () {},
        );

    await expectLater(apply(after: 3, generation: 1), throwsStateError);
    expect((await repository.cursor()).lastSeq, 0);
    expect(await repository.rowPayload('tag', 'remote-tag'), isNull);

    await expectLater(apply(after: 0, generation: 2), throwsStateError);
    expect(
      await repository.rowPayload('tag', 'remote-tag'),
      isNull,
      reason: '世代不一致时不能把这一页写进库',
    );
    expect(await repository.pendingCount(), 0);
  });

  test('已经推过一批之后不再登记首次同步基线', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repository = SyncRepository(db);
    await repository.acceptCloud(0, 1);
    final writes = WriteTransactions(db, clock: () => DateTime.parse(_time));
    await writes.run(
      (txn) => txn.insertValues('tag', {'id': 'local', 'name': '本机'}),
    );

    await expectLater(repository.queueBaseline(() {}), throwsStateError);
    expect(await repository.baselinePushStarted(), isFalse);
    expect((await repository.cursor()).generation, 1);
    expect(await repository.pendingCount(), 1, reason: '拒绝登记基线时不改写待推队列');
  });

  test('推送回执的世代与本机游标世代不一致时不出队', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final repository = SyncRepository(db);
    await repository.acceptCloud(0, 1);
    final writes = WriteTransactions(db, clock: () => DateTime.parse(_time));
    await writes.run(
      (txn) => txn.insertValues('tag', {'id': 'local', 'name': '本机'}),
    );
    final sent = await repository.snapshot();
    expect(sent, hasLength(1));

    await expectLater(
      repository.acknowledge(
        sent,
        const ServerSyncPushResult(
          head: 1,
          generation: 2,
          rows: [
            SyncPushAckRow(
              tableName: 'tag',
              rowId: 'local',
              serverSeq: 1,
              accepted: true,
            ),
          ],
        ),
        generation: 2,
        checkIdentity: () {},
      ),
      throwsStateError,
    );
    expect((await repository.cursor()).generation, 1);
    expect(await repository.pendingCount(), 1, reason: '世代变化时保留待推记录，等下一轮重新推送');
  });

  test('链接两端指向本机已经没有的旧表时跳过，不记成断头关联', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    // 升级或删表之后可能留下这种关联：两端都不是本机认识的同步表。
    await db.execute(
      'INSERT INTO link '
      '(id, kind, source_table, source_id, target_table, target_id, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      [
        'legacy-link',
        'about',
        'legacy_note',
        'legacy-note-1',
        'legacy_note',
        'legacy-note-2',
        _time,
        _time,
      ],
    );

    final repository = SyncRepository(db);
    await repository.applyPage(
      _finalPage(1, [_remoteTag(1)]),
      after: 0,
      generation: 1,
      checkIdentity: () {},
    );

    expect(await repository.cursor(), (lastSeq: 1, generation: 1));
    expect(
      (await repository.conflicts()).items,
      isEmpty,
      reason: '旧表不在同步表与本地辅助表里，引用核对直接跳过',
    );
  });

  test('setSyncClock 在缺少 hlc_last_ms 时插入，且不回退已领先的本机时钟', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final future = DateTime.utc(2028, 1, 1);
    final futureMs = future.millisecondsSinceEpoch;
    final earlierMs = DateTime.utc(2027, 6, 1).millisecondsSinceEpoch;

    await db.writeGenerated(
      (drift) => drift.setSyncClock('$futureMs', future.toIso8601String()),
    );
    expect(
      await db.selectGenerated(
        (drift) => drift.appMetaValue('hlc_last_ms').getSingleOrNull(),
      ),
      '$futureMs',
    );

    await db.writeGenerated(
      (drift) => drift.setSyncClock('$earlierMs', future.toIso8601String()),
    );
    expect(
      await db.selectGenerated(
        (drift) => drift.appMetaValue('hlc_last_ms').getSingleOrNull(),
      ),
      '$futureMs',
    );
  });

  test('链接指向缺少 id 列的本地辅助表时跳过核对，不回滚同步页', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await db.execute(
      'INSERT INTO link '
      '(id, kind, source_table, source_id, target_table, target_id, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      [
        'aux-link',
        'about',
        'app_meta',
        'hlc_last_ms',
        'sync_outbox',
        'row-1',
        _time,
        _time,
      ],
    );

    final repository = SyncRepository(db);
    await repository.applyPage(
      _finalPage(1, [_remoteTag(1)]),
      after: 0,
      generation: 1,
      checkIdentity: () {},
    );

    expect(await repository.cursor(), (lastSeq: 1, generation: 1));
    expect((await repository.conflicts()).items, isEmpty);
  });
}

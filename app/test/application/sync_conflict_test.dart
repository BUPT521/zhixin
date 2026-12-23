// 同步冲突行隔离：约束错误只跳过该行并推进游标，结构与协议错误仍整页回滚；
// 记录上限、重试回退与忽略清空各走一遍，并核对同步状态暴露的条数与原因。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/sync_repository.dart';
import 'package:zhixin/domain/models/sync_conflict.dart';
import 'package:zhixin/domain/models/server_models.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

void main() {
  const time = '2026-12-21T04:00:00.000Z';
  DateTime clock() => DateTime.parse(time);

  SyncRowData goal(int seq, {required String id}) => SyncRowData(
    tableName: 'tag',
    rowId: id,
    updatedAt: time,
    serverSeq: seq,
    payload: {
      'id': id,
      'name': 'remote',
      'created_at': time,
      'updated_at': time,
      'target_date': null,
      'is_pinned': 0,
      'deleted_at': null,
    },
  );

  SyncRowData pageRow(int seq, {required String id, int pageNo = 1}) =>
      SyncRowData(
        tableName: 'material_page',
        rowId: id,
        updatedAt: time,
        serverSeq: seq,
        payload: {
          'id': id,
          'material_id': 'm',
          'page_no': pageNo,
          'label': '第 $pageNo 页',
          'content': '',
          'image_hashes_json': '[]',
          'created_at': time,
          'updated_at': time,
          'deleted_at': null,
        },
      );

  Future<void> seedMaterial(TestRig rig) => insertRow(rig.raw, 'material', {
    'id': 'm',
    'title': 'doc',
    'source_kind': 'pdf',
    'created_at': time,
    'updated_at': time,
  });

  Future<int> apply(SyncRepository repo, int after, List<SyncRowData> rows) =>
      repo.applyPage(
        ServerSyncPullResult(
          head: rows.last.serverSeq,
          generation: 1,
          hasMore: false,
          resetRequired: false,
          rows: rows,
        ),
        after: after,
        generation: 1,
        checkIdentity: () {},
      );

  test('取值不符合 CHECK 的行被跳过，游标推进并记录冲突', () async {
    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final repo = SyncRepository(rig.db, clock: clock);
    await seedMaterial(rig);

    expect(await apply(repo, 0, [pageRow(1, id: 'p1')]), 1);
    final badPinned = goal(2, id: 'g2')..payload!['is_pinned'] = 2;
    expect(await apply(repo, 1, [badPinned, goal(3, id: 'g3')]), 3);

    expect(await repo.cursor(), (lastSeq: 3, generation: 1));
    expect(await repo.rowPayload('tag', 'g2'), isNull);
    expect(await repo.rowPayload('material_page', 'p1'), isNotNull);
    expect((await repo.rowPayload('tag', 'g3'))!['name'], 'remote');

    final summary = await repo.conflicts();
    expect(summary.count, 1);
    expect(summary.truncated, isFalse);
    final conflict = summary.items.single;
    expect(conflict.tableName, 'tag');
    expect(conflict.rowId, 'g2');
    expect(conflict.serverSeq, 2);
    expect(conflict.reason, contains('检查约束'));
    expect(conflict.recordedAt, '2026-12-21T04:00:00.001Z');
    expect(summary.latest?.reason, conflict.reason);
  });

  test('CHECK 约束按行隔离，结构错误仍整页回滚', () async {
    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final repo = SyncRepository(rig.db, clock: clock);
    await seedMaterial(rig);

    expect(await apply(repo, 0, [pageRow(1, id: 'p1')]), 1);
    expect(
      await apply(repo, 1, [
        pageRow(2, id: 'p2', pageNo: 0),
        goal(3, id: 'g2'),
      ]),
      3,
    );
    expect(await repo.cursor(), (lastSeq: 3, generation: 1));
    expect((await repo.conflicts()).items.single.reason, contains('检查约束'));

    final invalid = goal(4, id: 'g3');
    invalid.payload!.remove('name');
    await expectLater(apply(repo, 3, [invalid]), throwsFormatException);
    expect(await repo.cursor(), (lastSeq: 3, generation: 1));
    expect(await repo.rowPayload('tag', 'g3'), isNull);
    expect((await repo.conflicts()).count, 1, reason: '回滚的页不保留新记录');
  });

  test('记录超过上限时丢最旧的一条并标记截断', () async {
    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final repo = SyncRepository(rig.db, clock: clock);

    for (var seq = 1; seq <= syncConflictLimit + 1; seq++) {
      expect(
        await apply(repo, seq - 1, [pageRow(seq, id: 'p$seq', pageNo: 0)]),
        seq,
      );
    }
    final summary = await repo.conflicts();
    expect(summary.count, syncConflictLimit);
    expect(summary.truncated, isTrue);
    expect(summary.items.first.serverSeq, 2);
    expect(summary.items.last.serverSeq, syncConflictLimit + 1);
    expect(await repo.cursor(), (
      lastSeq: syncConflictLimit + 1,
      generation: 1,
    ));
  });

  test('重试把游标回退到最早一条冲突之前并清空记录', () async {
    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final repo = SyncRepository(rig.db, clock: clock);
    await seedMaterial(rig);
    expect(await apply(repo, 0, [pageRow(1, id: 'p1')]), 1);
    expect(
      await apply(repo, 1, [
        pageRow(2, id: 'p2', pageNo: 0),
        goal(3, id: 'g3'),
        goal(4, id: 'g4'),
      ]),
      4,
    );
    expect(await apply(repo, 4, [goal(5, id: 'g5')]), 5);
    await rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'local', 'name': 'local'}),
    );

    expect(await repo.retryConflicts(), isTrue);
    expect(await repo.cursor(), (lastSeq: 1, generation: 1));
    expect((await repo.conflicts()).count, 0);
    expect(await repo.pendingCount(), 1, reason: '待推行不受游标回退影响');
    expect(
      (await repo.rowPayload('tag', 'g5'))!['name'],
      'remote',
      reason: '重试只回退游标，不改写已经拉取到的业务行',
    );
    expect(await repo.retryConflicts(), isFalse, reason: '没有记录时不改游标');
  });

  test('忽略只清空记录，游标不动', () async {
    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final repo = SyncRepository(rig.db, clock: clock);

    expect(await apply(repo, 0, [pageRow(1, id: 'p1', pageNo: 0)]), 1);
    expect((await repo.conflicts()).count, 1);
    await repo.clearConflicts();
    expect((await repo.conflicts()).count, 0);
    expect(await repo.cursor(), (lastSeq: 1, generation: 1));
  });

  test('同步状态给出冲突条数与最近原因，重试与忽略都更新状态', () async {
    final server = FakeServer();
    final dir = await Directory.systemTemp.createTemp('zhixin_sync_conflict_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'sync-conflict@example.com',
      password: 'password123',
      code: '123456',
    );
    await account.setAutoSync(false);

    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: rig.cache,
      clock: clock,
      recordFailure: (_, _, {required kind}) {},
    );
    addTearDown(sync.close);
    await seedMaterial(rig);

    await apply(sync.repo, 0, [
      pageRow(1, id: 'p1', pageNo: 0),
      goal(2, id: 'g2'),
    ]);
    final before = await sync.status();
    expect(before.conflictCount, 1);
    expect(before.conflictReason, contains('检查约束'));
    expect(before.conflictsTruncated, isFalse);

    final retried = await sync.retryConflicts();
    expect(retried.moved, isTrue);
    expect(retried.scheduled, isFalse, reason: '自动同步关闭时不排期');
    expect((await sync.repo.cursor()).lastSeq, 0);
    final afterRetry = await sync.status();
    expect(afterRetry.conflictCount, 0);
    expect(afterRetry.conflictReason, isNull);

    await apply(sync.repo, 0, [pageRow(3, id: 'p3', pageNo: 0)]);
    expect((await sync.status()).conflictCount, 1);
    await sync.ignoreConflicts();
    expect((await sync.status()).conflictCount, 0);
    expect((await sync.repo.cursor()).lastSeq, 3);
  });
}

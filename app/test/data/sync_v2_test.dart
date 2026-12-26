import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/data_package_service.dart';

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/drift/drift_raw.dart';
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/guarded_database.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/sync_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/application/sync_service.dart' show SyncDatabaseReplaced;
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

void main() {
  late SyncRepository repo;
  late WriteTransactions writes;
  late DriftRawDatabase raw;
  const time = '2026-12-15T00:00:00.000Z';
  const table = 'tag';
  void check() {}
  setUp(() {
    raw = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    addTearDown(raw.close);
    repo = SyncRepository(raw);
    writes = WriteTransactions(raw, clock: () => DateTime.parse(time));
  });
  SyncRowData row(int seq, {bool deleted = false, String id = 'a'}) =>
      SyncRowData(
        tableName: table,
        rowId: id,
        updatedAt: time,
        serverSeq: seq,
        deletedAt: deleted ? time : null,
        payload: deleted
            ? null
            : <String, Object?>{
                'id': id,
                'name': 'remote',
                'created_at': time,
                'updated_at': time,
                'target_date': null,
                'is_pinned': 0,
                'deleted_at': null,
              },
      );
  SyncRowData pageRow(
    int seq, {
    required String id,
    String materialId = 'm',
    int pageNo = 1,
    String? imageHash,
  }) => SyncRowData(
    tableName: 'material_page',
    rowId: id,
    updatedAt: time,
    serverSeq: seq,
    payload: {
      'id': id,
      'material_id': materialId,
      'page_no': pageNo,
      'label': '第 $pageNo 页',
      'content': '',
      'image_hashes_json': imageHash == null ? '[]' : '["$imageHash"]',
      'created_at': time,
      'updated_at': time,
      'deleted_at': null,
    },
  );
  SyncRowData materialRow(int seq, {String id = 'm'}) => SyncRowData(
    tableName: 'material',
    rowId: id,
    updatedAt: time,
    serverSeq: seq,
    payload: {
      'id': id,
      'title': 'doc',
      'source_kind': 'text',
      'source_file_name': null,
      'source_file_hash': null,
      'last_read_page': 1,
      'outline_json': null,
      'created_at': time,
      'updated_at': time,
      'deleted_at': null,
    },
  );
  Future<int> apply(int after, List<SyncRowData> rows) => repo.applyPage(
    ServerSyncPullResult(
      head: rows.last.serverSeq,
      generation: 1,
      hasMore: false,
      resetRequired: false,
      rows: rows,
    ),
    after: after,
    generation: 1,
    checkIdentity: check,
  );
  Future<void> insert() => writes.run(
    (txn) => txn.insertValues(table, {'id': 'a', 'name': 'first'}),
  );

  test('两端同步后仍能区分未评价与未掌握，不产生回传记录', () async {
    final source = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    addTearDown(source.close);
    final questions = QuestionRepository(source);
    final newId = await questions.create(stem: '新收的题');
    final ratedId = await questions.create(
      stem: '已经评价的题',
      mastery: QuestionMastery.unmastered,
    );
    final sent = await SyncRepository(source).snapshot();
    expect(sent, hasLength(2));
    expect(
      sent.singleWhere((e) => e.rowId == newId).payload!['mastery'],
      'unrated',
    );
    final incoming = [
      for (final (index, item) in sent.indexed)
        SyncRowData.fromJson({...item.toJson(), 'server_seq': index + 1}),
    ];
    await apply(0, incoming);
    final received = QuestionRepository(raw);
    expect(
      (await received.list(mastery: QuestionMastery.unrated)).single.id,
      newId,
    );
    expect(
      (await received.list(mastery: QuestionMastery.unmastered)).single.id,
      ratedId,
    );
    expect(await repo.pendingCount(), 0);
  });

  test('同毫秒连续写入和时钟回拨时，只有提交才推进水位', () async {
    Future<String> stamp(WriteTransactions tx) =>
        tx.run((txn) async => txn.stamp);
    expect(await stamp(writes), time);
    await expectLater(
      writes.run<void>((txn) async {
        expect(txn.stamp, '2026-12-15T00:00:00.001Z');
        throw StateError('回滚');
      }),
      throwsStateError,
    );
    expect(await stamp(writes), '2026-12-15T00:00:00.001Z');
    final slow = WriteTransactions(raw, clock: () => DateTime.utc(2025));
    expect(await stamp(slow), '2026-12-15T00:00:00.002Z');
  });

  test('未命中本机的远端墓碑在重启后仍约束同主键的重建时间', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_hlc_');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/db';
    DateTime clock() => DateTime.parse(time);
    final db = await openZhixinDatabase(path: path, clock: clock);
    try {
      repo = SyncRepository(db, clock: clock);
      await apply(0, [
        SyncRowData(
          tableName: table,
          rowId: 'a',
          updatedAt: time,
          deletedAt: '2026-12-15T08:00:03.125+08:00',
          serverSeq: 1,
          payload: null,
        ),
        row(2, id: 'b'),
      ]);
    } finally {
      await db.close();
    }
    final reopened = await openZhixinDatabase(path: path, clock: clock);
    addTearDown(reopened.close);
    writes = WriteTransactions(reopened, clock: clock);
    await insert();
    final result = await reopened.rawQuery(
      "SELECT updated_at FROM tag WHERE id='a'",
    );
    expect(result.single['updated_at'], '2026-12-15T00:00:03.126Z');
  });

  test('同版备份恢复时按最新业务时间初始化写入水位', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_hlc_seed_');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/db';
    final db = await openZhixinDatabase(path: path);
    try {
      await db.execute(
        'INSERT INTO tag (id,name,created_at,updated_at,deleted_at) VALUES (?,?,?,?,?)',
        ['a', 'old', time, time, '2026-12-15T08:00:02.999+08:00'],
      );
      final service = DataPackageService(
        filesDir: dir.path,
        dbPath: path,
        appVersion: 'test',
        schemaVersion: zhixinSchemaVersion,
      );
      final inspection = await service.inspectPackage(
        await service.exportPackage(),
      );
      addTearDown(inspection.dispose);
      final reopened = await openZhixinDatabase(path: inspection.databasePath);
      addTearDown(reopened.close);
      final slow = WriteTransactions(
        reopened,
        clock: () => DateTime.parse(time),
      );
      expect(
        await slow.run((txn) async => txn.stamp),
        '2026-12-15T00:00:03.000Z',
      );
    } finally {
      await db.close();
    }
  });

  test('拉取正文和墓碑统一写入 UTC 毫秒时间', () async {
    await apply(0, [
      SyncRowData(
        tableName: table,
        rowId: 'a',
        serverSeq: 1,
        updatedAt: '2026-12-15T00:00:00.12Z',
        payload: {
          ...row(1).payload!,
          'created_at': '2026-12-15T08:00:00+08:00',
        },
      ),
    ]);
    final live = (await repo.rowPayload(table, 'a'))!;
    expect(live['created_at'], time);
    expect(live['updated_at'], '2026-12-15T00:00:00.120Z');
    await apply(1, [
      const SyncRowData(
        tableName: table,
        rowId: 'a',
        serverSeq: 2,
        updatedAt: '2026-12-15T00:00:02Z',
        deletedAt: '2026-12-14T19:00:01.123456-05:00',
      ),
    ]);
    final deleted = (await repo.rowPayload(table, 'a'))!;
    expect(deleted['updated_at'], '2026-12-15T00:00:02.000Z');
    expect(deleted['deleted_at'], '2026-12-15T00:00:01.123Z');
  });
  test('材料、导入页和回执共用外层事务时间', () async {
    DateTime unexpectedClock() => throw StateError('事务内不应另读时钟');
    await writes.run((txn) async {
      await MaterialRepository(raw, clock: unexpectedClock).createWithPages(
        title: '导入测试',
        pages: [
          (
            pageNo: 1,
            content: '正文',
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
        transaction: txn,
      );
      await ActionReceiptRepository(raw, clock: unexpectedClock).create(
        actionKind: 'import',
        summary: '导入',
        undoPayloadJson: '{}',
        transaction: txn,
      );
    });
    for (final name in ['material', 'material_page']) {
      final data = (await raw.rawQuery(
        'SELECT created_at, updated_at FROM $name',
      )).single;
      expect(data['created_at'], time);
      expect(data['updated_at'], time);
    }
    final receipt = (await raw.rawQuery(
      'SELECT created_at, expires_at FROM action_receipt',
    )).single;
    expect(receipt['created_at'], time);
    expect(receipt['expires_at'], '2026-12-18T00:00:00.000Z');
  });
  test('拉取新增、删除和恢复不产生回传', () async {
    await apply(0, [row(1)]);
    expect((await repo.rowPayload(table, 'a'))!['created_at'], time);
    await apply(1, [row(2, deleted: true)]);
    expect((await repo.rowPayload(table, 'a'))!['deleted_at'], time);
    await apply(2, [row(3)]);
    expect((await repo.rowPayload(table, 'a'))!['deleted_at'], isNull);
    expect(await repo.pendingCount(), 0);
  });
  test('待推送条数按队列行数统计，与逐行读取的结果一致', () async {
    await insert();
    expect(await repo.pendingCount(), 1);
    await writes.run(
      (txn) => txn.insertValues(table, {'id': 'b', 'name': 'second'}),
    );
    await writes.run(
      (txn) => txn.insertValues(table, {'id': 'c', 'name': 'third'}),
    );
    expect(await repo.pendingCount(), 3);
    expect(await repo.pending(), hasLength(3));
    await writes.run(
      (txn) => txn.executor.execute(
        'DELETE FROM sync_outbox WHERE row_id = ?',
        ['b'],
      ),
    );
    expect(await repo.pendingCount(), 2);
  });
  test('未知表、未知列、缺列或类型错误回滚整页和游标', () async {
    expect(await apply(0, [row(1)]), 1);
    await expectLater(
      apply(1, [
        const SyncRowData(
          tableName: 'unknown',
          rowId: 'x',
          updatedAt: time,
          serverSeq: 2,
        ),
      ]),
      throwsFormatException,
    );
    expect((await repo.cursor()).lastSeq, 1);
    expect((await repo.rowPayload(table, 'a'))!['name'], 'remote');

    for (final mutate in <void Function(Map<String, Object?>)>[
      (data) => data['unknown'] = 'x',
      (data) => data.remove('is_pinned'),
      (data) => data.remove('target_date'),
      (data) => data.remove('name'),
      (data) => data['name'] = 123,
      (data) => data['created_at'] = 'not-a-time',
    ]) {
      final invalid = row(2, id: 'b');
      mutate(invalid.payload!);
      await expectLater(apply(1, [invalid]), throwsFormatException);
      expect(await repo.rowPayload(table, 'b'), isNull);
      expect((await repo.cursor()).lastSeq, 1);
    }
  });

  test('页内序号重复时撤销整页及游标', () async {
    await expectLater(
      apply(0, [row(1), row(1, id: 'b')]),
      throwsFormatException,
    );
    expect(await repo.rowPayload(table, 'a'), isNull);
    expect((await repo.cursor()).lastSeq, 0);
  });

  test('拉取的子行先于父行到达仍能落库，父行在下一页到达后补齐关系', () async {
    // 同一页内：material_page 的服务端序号比它引用的 material 小。
    expect(await apply(0, [pageRow(1, id: 'p1'), materialRow(2)]), 2);
    expect(await repo.rowPayload('material_page', 'p1'), isNotNull);
    expect((await repo.rowPayload('material', 'm'))!['title'], 'doc');
    expect(
      (await raw.rawQuery('PRAGMA foreign_keys')).single['foreign_keys'],
      1,
      reason: '应用完一页之后必须恢复外键检查',
    );

    // 跨页：第一页只有子行，父行在下一页才到，两页都要完成且外键检查恢复。
    Future<int> applyPage(
      List<SyncRowData> rows, {
      required int head,
      required int after,
      required bool hasMore,
    }) => repo.applyPage(
      ServerSyncPullResult(
        head: head,
        generation: 1,
        hasMore: hasMore,
        resetRequired: false,
        rows: rows,
      ),
      after: after,
      generation: 1,
      checkIdentity: check,
    );
    expect(
      await applyPage(
        [pageRow(3, id: 'p2', materialId: 'm2')],
        head: 4,
        after: 2,
        hasMore: true,
      ),
      3,
    );
    expect(await repo.rowPayload('material_page', 'p2'), isNotNull);
    expect(
      (await raw.rawQuery('PRAGMA foreign_keys')).single['foreign_keys'],
      1,
      reason: '父行还没到、页已经提交时也要恢复外键检查',
    );
    expect(
      await applyPage(
        [materialRow(4, id: 'm2')],
        head: 4,
        after: 3,
        hasMore: false,
      ),
      4,
    );
    expect((await repo.rowPayload('material', 'm2'))!['title'], 'doc');
    expect(await repo.cursor(), (lastSeq: 4, generation: 1));
    expect(
      await raw.rawQuery('PRAGMA foreign_key_check'),
      isEmpty,
      reason: '整份拉取完成后不应留下没有父行的记录',
    );
  });

  test('CHECK 约束错误按行隔离：游标推进、冲突被记录、其余行照常应用', () async {
    await raw.execute(
      'INSERT INTO material (id, title, source_kind, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?)',
      ['m', 'doc', 'pdf', time, time],
    );
    await apply(0, [pageRow(1, id: 'p1')]);
    expect(
      await apply(1, [pageRow(2, id: 'p2', pageNo: 0), row(3, id: 'g2')]),
      3,
    );
    expect((await repo.cursor()).lastSeq, 3);
    expect(await repo.rowPayload('material_page', 'p2'), isNull);
    expect(await repo.rowPayload('material_page', 'p1'), isNotNull);
    expect((await repo.rowPayload(table, 'g2'))!['name'], 'remote');
    final conflicts = await repo.conflicts();
    expect(conflicts.count, 1);
    expect(conflicts.truncated, isFalse);
    expect(conflicts.items.single.tableName, 'material_page');
    expect(conflicts.items.single.rowId, 'p2');
    expect(conflicts.items.single.serverSeq, 2);
    expect(conflicts.items.single.reason, contains('检查约束'));
    expect(conflicts.latest?.reason, contains('检查约束'));
    expect(await repo.pendingCount(), 0, reason: '冲突行没有进入待推队列');
    expect(
      (await raw.rawQuery('PRAGMA foreign_keys')).single['foreign_keys'],
      1,
      reason: '隔离冲突行之后外键检查也要恢复',
    );
  });
  test('CHECK 约束按行隔离，结构错误仍整页回滚', () async {
    await raw.execute(
      'INSERT INTO material (id, title, source_kind, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?)',
      ['m', 'doc', 'pdf', time, time],
    );
    await apply(0, [pageRow(1, id: 'p1')]);

    expect(
      await apply(1, [pageRow(2, id: 'p2', pageNo: 0), row(3, id: 'g2')]),
      3,
    );
    expect((await repo.cursor()).lastSeq, 3);
    expect(await repo.rowPayload('material_page', 'p2'), isNull);
    expect(await repo.rowPayload('material_page', 'p1'), isNotNull);
    expect((await repo.rowPayload(table, 'g2'))!['name'], 'remote');
    expect((await repo.conflicts()).items.single.reason, contains('检查约束'));

    final invalid = row(4, id: 'g3');
    invalid.payload!.remove('name');
    await expectLater(
      apply(3, [invalid]),
      throwsA(isA<FormatException>()),
      reason: '缺必需列属于结构错误，整页拒绝',
    );
    expect((await repo.cursor()).lastSeq, 3);
    expect(await repo.rowPayload(table, 'g3'), isNull);
    expect((await repo.conflicts()).count, 1, reason: '回滚的页不保留新记录');
  });

  test('附件任务随页提交和回滚，孤儿附件按宽限期回收', () async {
    final root = await Directory.systemTemp.createTemp('zhixin_sync_assets_');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    // 孤儿回收按文件修改时间与宽限期比较，文件时间取真实时钟，所以这里也从
    // 当前时刻起算，再手动向前推进。
    var now = DateTime.now();
    DateTime clock() => now;
    await writes.run(
      (txn) => txn.insertValues('material', {
        'id': 'm',
        'title': 'doc',
        'source_kind': 'pdf',
        'created_at': time,
        'updated_at': time,
      }),
    );
    final bytes = Uint8List.fromList([1, 2, 3]);
    final hash = AssetStore.hashBytes(bytes);
    final assets = AssetStore(filesDir: root.path, clock: clock);
    Future<int> applyWithAsset(SyncRowData row) => repo.applyPage(
      ServerSyncPullResult(
        head: row.serverSeq,
        generation: 1,
        hasMore: false,
        resetRequired: false,
        rows: [row],
      ),
      after: 0,
      generation: 1,
      checkIdentity: check,
    );

    final invalid = pageRow(1, id: 'p1', imageHash: hash);
    invalid.payload!.remove('page_no');
    await expectLater(applyWithAsset(invalid), throwsA(isA<FormatException>()));
    expect(await AssetStore.currentHashes(raw), isEmpty, reason: '失败页不留业务引用');
    expect(await repo.pendingAssets(), isEmpty);
    expect((await repo.cursor()).lastSeq, 0);

    // 本页成功后，引用与待下载任务先可见，随后才写入图片。
    expect(await applyWithAsset(pageRow(1, id: 'p1', imageHash: hash)), 1);
    expect(await repo.pendingAssets(), {hash});
    await assets.putBytes(raw, hash, bytes);
    await repo.finishAsset(hash, check);
    expect(await repo.pendingAssets(), isEmpty);
    expect(await AssetStore.currentHashes(raw), {hash});
    expect(await assets.readBytes(raw, hash), bytes);
    expect((await repo.cursor()).lastSeq, 1);

    // 另写一份没有引用的附件，宽限期内保留，超过宽限期后被回收。
    final orphan = Uint8List.fromList([4, 5, 6]);
    final orphanHash = AssetStore.hashBytes(orphan);
    await assets.putBytes(raw, orphanHash, orphan);
    now = now.add(const Duration(hours: 1));
    expect(
      await assets.collectOrphanFiles(
        raw,
        keep: await AssetStore.currentHashes(raw),
      ),
      0,
      reason: '宽限期内的新文件先留着，避免刚写入就被清掉',
    );
    now = now.add(const Duration(hours: 24));
    expect(
      await assets.collectOrphanFiles(
        raw,
        keep: await AssetStore.currentHashes(raw),
      ),
      1,
    );
    expect(await assets.objectHashes(raw), {hash});
  });

  test('接收云端时本机还有待推记录就拒绝登记游标', () async {
    await insert();
    await repo.queueBaseline(check);
    expect(await repo.pendingCount(), 1);

    await expectLater(repo.acceptCloud(0, 1), throwsStateError);
    expect(await repo.cursor(), (lastSeq: 0, generation: 0));
    expect(await repo.pendingCount(), 1);

    await writes.run((txn) => txn.executor.execute('DELETE FROM sync_outbox'));
    await repo.acceptCloud(0, 1);
    expect(await repo.cursor(), (lastSeq: 0, generation: 1));
  });
  test('推送期间同毫秒的再次编辑保留在队列', () async {
    await insert();
    final sent = await repo.snapshot();
    final client = ServerClient(
      baseUrl: 'https://example.org',
      httpClient: MockClient((req) async {
        expect(req.url.path, '/v2/sync/push');
        expect(jsonDecode(req.body)['rows'].single['payload']['name'], 'first');
        await writes.run(
          (txn) => txn.updateValues(table, 'a', {'name': 'next'}),
        );
        return http.Response(
          jsonEncode({
            'head': 1,
            'generation': 1,
            'results': [
              {
                'table_name': table,
                'row_id': 'a',
                'server_seq': 1,
                'applied': true,
              },
            ],
          }),
          200,
        );
      }),
    );
    final ack = await client.pushRows('token', generation: 1, rows: sent);
    expect(ack.rows.single.accepted, isTrue);
    await repo.acknowledge(sent, ack, generation: 1, checkIdentity: check);
    expect(await repo.pendingCount(), 1);
    await expectLater(apply(0, [row(1)]), throwsStateError);
    expect((await repo.rowPayload(table, 'a'))!['name'], 'next');

    // 服务端会省略时间末尾的零。只有本轮确认的原版本能跳过待推冲突。
    final original = sent.single;
    Future<int> pull(String updatedAt) => repo.applyPage(
      ServerSyncPullResult(
        head: 2,
        generation: 1,
        hasMore: false,
        resetRequired: false,
        rows: [
          SyncRowData(
            tableName: table,
            rowId: 'a',
            serverSeq: 1,
            updatedAt: updatedAt,
            payload: original.payload,
          ),
          row(2, id: 'b'),
        ],
      ),
      after: 0,
      generation: 1,
      checkIdentity: check,
      echoes: {
        ack.rows.single.serverSeq: (table, 'a', original.updatedAt, null),
      },
    );
    await expectLater(pull('2026-12-15T00:00:01Z'), throwsStateError);
    expect((await repo.cursor()).lastSeq, 0);
    expect(await pull('2026-12-15T00:00:00Z'), 2);
    expect((await repo.rowPayload(table, 'b'))!['name'], 'remote');
    expect((await repo.snapshot()).single.payload!['name'], 'next');
  });
  test('回执缺失保留待推送记录', () async {
    await insert();
    await expectLater(
      repo.acknowledge(
        await repo.snapshot(),
        const ServerSyncPushResult(head: 1, generation: 1),
        generation: 1,
        checkIdentity: check,
      ),
      throwsFormatException,
    );
    expect(await repo.pendingCount(), 1);
  });

  test('整库恢复隔离本机队列，确认重建后更新世代', () async {
    await insert();
    await repo.markRestored();
    expect(await repo.needsRebaseline(), isTrue);
    expect(await repo.pendingCount(), 0);
    final snapshot = await repo.snapshot(all: true);
    expect(snapshot.single.rowId, 'a');
    await repo.finishRebaseline(
      snapshot,
      const ServerSyncRebaselineResult(head: 1, generation: 2),
      check,
    );
    expect(await repo.needsRebaseline(), isFalse);
    expect(await repo.cursor(), (lastSeq: 1, generation: 2));
  });
  test('账号切换使整页事务回滚', () async {
    await expectLater(
      repo.applyPage(
        ServerSyncPullResult(
          head: 1,
          generation: 1,
          hasMore: false,
          resetRequired: false,
          rows: [row(1)],
        ),
        after: 0,
        generation: 1,
        checkIdentity: () => throw StateError('changed'),
      ),
      throwsStateError,
    );
    expect((await repo.cursor()).lastSeq, 0);
    expect(await repo.rowPayload(table, 'a'), isNull);
  });

  test('换库之后回执与拉取页都不写入新库', () async {
    final first = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    final second = DriftRawDatabase(AppDatabase(NativeDatabase.memory()));
    var current = first;
    final guarded = GuardedDatabase(
      gate: DatabaseGate(),
      resolve: () => current,
    );
    addTearDown(() async {
      await guarded.close();
      await first.close();
    });
    final repository = SyncRepository(guarded);
    await WriteTransactions(guarded)
        .run((txn) => txn.insertValues(table, {'id': 'a', 'name': 'first'}));

    // 恢复或清空把连接换成另一份库，并推进换库代次；守卫按新代次作废旧一轮。
    var epoch = 0;
    void checkIdentity() {
      if (epoch != 0) throw const SyncDatabaseReplaced();
    }

    current = second;
    guarded.connectionReplaced();
    epoch = 1;

    await expectLater(
      repository.acknowledge(
        [
          SyncPushRowInput(
            tableName: table,
            rowId: 'a',
            updatedAt: time,
            payload: {
              'id': 'a',
              'name': 'first',
              'created_at': time,
              'updated_at': time,
            },
          ),
        ],
        const ServerSyncPushResult(
          head: 1,
          generation: 1,
          rows: [
            SyncPushAckRow(
              tableName: table,
              rowId: 'a',
              serverSeq: 1,
              accepted: true,
            ),
          ],
        ),
        generation: 1,
        checkIdentity: checkIdentity,
      ),
      throwsA(isA<SyncDatabaseReplaced>()),
    );
    await expectLater(
      repository.applyPage(
        ServerSyncPullResult(
          head: 1,
          generation: 1,
          hasMore: false,
          resetRequired: false,
          rows: [row(1, id: 'b')],
        ),
        after: 0,
        generation: 1,
        checkIdentity: checkIdentity,
      ),
      throwsA(isA<SyncDatabaseReplaced>()),
    );

    expect(
      await second.rawQuery(
        "SELECT key FROM app_meta WHERE key IN ('sync_generation','sync_last_seq')",
      ),
      isEmpty,
      reason: '换库之后不得把旧一轮的游标写进新库',
    );
    expect(
      await second.rawQuery('SELECT 1 FROM tag'),
      isEmpty,
      reason: '换库之后不得把旧一轮拉到的行写进新库',
    );
  });

  test('备份包含按哈希分目录的附件，恢复后等待确认重建', () async {
    final root = await Directory.systemTemp.createTemp('zhixin_v2_');
    final path = '${root.path}/zhixin.db';
    final service = DataPackageService(
      filesDir: root.path,
      dbPath: path,
      appVersion: '1.0.0',
      schemaVersion: zhixinSchemaVersion,
    );
    final data = Uint8List.fromList([1, 2, 3]);
    final hash = sha256.convert(data).toString();
    final assets = AssetStore(filesDir: root.path);
    open() => openZhixinDatabaseInCurrentIsolate(path: path);
    var db = await open();
    try {
      await WriteTransactions(db).run((txn) async {
        await assets.putBytes(txn.executor, hash, data);
        await txn.insertValues('material', {
          'id': 'm',
          'title': 'sample',
          'source_kind': 'pdf',
          'source_file_hash': hash,
        });
      });
      final zip = await service.exportPackage();
      final inspection = await service.inspectPackage(zip);
      expect(
        await File(inspection.assets.values.single.stagedPath).readAsBytes(),
        data,
      );
      db = await service.restorePackage(
        inspection,
        currentDb: db,
        openDb: open,
      );
      expect(await assets.readBytes(db, hash), data);
      expect(await SyncRepository(db).needsRebaseline(), isTrue);
      expect(await SyncRepository(db).pendingCount(), 0);
    } finally {
      await db.close();
      await root.delete(recursive: true);
    }
  });
}

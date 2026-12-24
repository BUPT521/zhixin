// 换库代次与同步轮（整库恢复、清空、接收云端之后的旧代次作废）。
//
// 恢复与清空会关库、换文件再重开，`AppComposition` 用换库代次让旧代次的同步轮与
// 附件核对放弃写入（`SyncDatabaseReplaced`）。这里用注入的代次源核对重建确认、
// 推送回执、拉取页与存量附件核对，避免旧一轮的结果写进新库。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

/// 请求路径记录与“此刻换库”的注入点：换库发生在请求发出之前，效果等价于
/// 请求在途时恢复/清空推进了代次。
class _HookedClient extends http.BaseClient {
  _HookedClient(this._inner);

  final http.Client _inner;
  final List<String> paths = [];
  void Function(http.BaseRequest request)? beforeSend;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    paths.add('${request.method} ${request.url.path}');
    beforeSend?.call(request);
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

class _Epoch {
  int value = 0;

  int call() => value;
}

class _EpochRig {
  _EpochRig({
    required this.server,
    required this.epoch,
    required this.sync,
    required this.client,
    required this.rig,
    required this.userId,
  });

  final FakeServer server;
  final _Epoch epoch;
  final SyncService sync;
  final _HookedClient client;
  final TestRig rig;
  final String userId;
}

Future<_EpochRig> _openRig() async {
  final server = FakeServer();
  final dir = await Directory.systemTemp.createTemp('zhixin_db_epoch_');
  final epoch = _Epoch();
  final client = _HookedClient(server.client);
  final account = AccountService(
    store: AccountStore(MemorySecretStore()),
    devicePreferences: DevicePreferencesStore(filesDir: dir.path),
    syncPreferences: SyncPreferencesStore(filesDir: dir.path),
    clientFactory: (baseUrl) =>
        ServerClient(baseUrl: baseUrl, httpClient: client),
  );
  await account.setServerBaseUrl('http://server.test');
  final user = await account.register(
    identifier: 'epoch@example.com',
    password: 'password123',
    code: '123456',
  );
  final rig = await openTestRig();
  final sync = SyncService(
    account: account,
    database: rig.db,
    assets: rig.assets,
    cache: AttachmentCache(filesDir: () => dir.path),
    clock: systemClock,
    recordFailure: (_, _, {required kind}) {},
    databaseEpoch: epoch.call,
  );
  addTearDown(() async {
    await sync.close();
    account.dispose();
    await rig.close();
    client.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  return _EpochRig(
    server: server,
    epoch: epoch,
    sync: sync,
    client: client,
    rig: rig,
    userId: user.session!.userId,
  );
}

void main() {
  const time = '2026-12-15T00:00:00.000Z';

  test('读取云端状态时换库，不能生成跨库的重建确认', () async {
    final rig = await _openRig();
    rig.client.beforeSend = (request) {
      if (request.url.path == '/v2/sync/state') rig.epoch.value++;
    };
    await expectLater(
      rig.sync.prepareRebaseline(),
      throwsA(isA<SyncDatabaseReplaced>()),
    );
  });

  test('同一账号再次换库后，旧确认不能用新库重建云端', () async {
    final rig = await _openRig();
    final confirmation = await rig.sync.prepareRebaseline();
    rig.epoch.value++;
    rig.client.paths.clear();
    await expectLater(
      rig.sync.confirmRestore(confirmation),
      throwsA(isA<SyncDatabaseReplaced>()),
    );
    expect(rig.client.paths, isEmpty);
    expect((await rig.sync.prepareRebaseline()).databaseEpoch, rig.epoch.value);
  });

  test('推送回执在换库代次变化后不写入，游标与待推保持', () async {
    final rig = await _openRig();
    await rig.rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'a', 'name': '基线'}),
    );
    await rig.sync.syncNow(confirmBaseline: true);
    final baseline = await rig.sync.repo.cursor();
    expect(baseline.generation, greaterThan(0));

    await rig.rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'b', 'name': '在途'}),
    );
    expect(await rig.sync.repo.pendingCount(), 1);

    // 推送请求在途时换库：回执与游标都不能写进新库。
    rig.client.beforeSend = (request) {
      if (request.url.path == '/v2/sync/push') rig.epoch.value++;
    };
    await expectLater(rig.sync.syncNow(), throwsA(isA<SyncDatabaseReplaced>()));
    expect(await rig.sync.repo.pendingCount(), 1, reason: '回执没有落，待推要保留');
    expect(await rig.sync.repo.cursor(), baseline, reason: '游标不得推进');
    expect(
      await rig.sync.repo.rowPayload('tag', 'b'),
      isNotNull,
      reason: '本机记录必须保留',
    );

    // 代次稳定之后下一轮照常收尾，说明放弃只是一次性的。
    rig.client.beforeSend = null;
    await rig.sync.syncNow();
    expect(await rig.sync.repo.pendingCount(), 0);
    expect(
      (await rig.sync.repo.cursor()).lastSeq,
      greaterThanOrEqualTo(baseline.lastSeq + 1),
    );
  });

  test('拉取页在换库代次变化后不写入，游标停在页前', () async {
    final rig = await _openRig();
    await rig.rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'a', 'name': '基线'}),
    );
    await rig.sync.syncNow(confirmBaseline: true);
    final before = await rig.sync.repo.cursor();

    // 另一端写入一行，云端 head 前进。
    rig.server.v2Rows[rig.userId] = {
      ...?rig.server.v2Rows[rig.userId],
      'tag|remote': {
        'table_name': 'tag',
        'row_id': 'remote',
        'server_seq': before.lastSeq + 1,
        'updated_at': '2026-12-16T00:00:00.000Z',
        'payload': {
          'id': 'remote',
          'name': '另一端',
          'created_at': '2026-12-16T00:00:00.000Z',
          'updated_at': '2026-12-16T00:00:00.000Z',
          'target_date': null,
          'is_pinned': 0,
          'deleted_at': null,
        },
      },
    };
    rig.server.v2Heads[rig.userId] = before.lastSeq + 1;

    rig.client.beforeSend = (request) {
      if (request.url.path == '/v2/sync/pull') rig.epoch.value++;
    };
    await expectLater(rig.sync.syncNow(), throwsA(isA<SyncDatabaseReplaced>()));
    expect(await rig.sync.repo.cursor(), before, reason: '整页作废时游标不动');
    expect(
      await rig.sync.repo.rowPayload('tag', 'remote'),
      isNull,
      reason: '换库之后不得把旧一轮拉到的行写进新库',
    );
  });

  test('存量附件核对在换库代次变化后不写入', () async {
    final rig = await _openRig();
    final bytes = Uint8List.fromList(utf8.encode('讲义的源文件内容'));
    final hash = sha256.convert(bytes).toString();
    rig.server.blobs[rig.userId] = {hash: bytes};
    await rig.rig.assets.putBytes(rig.rig.raw, hash, bytes);
    await rig.rig.transactions.run(
      (txn) => txn.insertValues('material', {
        'id': 'm1',
        'title': '讲义',
        'source_kind': 'pdf',
        'source_file_hash': hash,
        'created_at': time,
        'updated_at': time,
      }),
    );
    await rig.sync.syncNow(confirmBaseline: true);

    // 删掉本机文件，模拟之后发现的缺件；核对必须从云端补回来。
    final file = await rig.rig.assets.fileFor(rig.rig.raw, hash);
    if (await file.exists()) await file.delete();
    expect(await rig.rig.assets.verify(rig.rig.raw, hash), isFalse);

    rig.client.beforeSend = (request) {
      if (request.method == 'GET' &&
          request.url.path.startsWith('/v1/blobs/')) {
        rig.epoch.value++;
      }
    };
    await expectLater(
      rig.sync.verifyAssets(),
      throwsA(isA<SyncDatabaseReplaced>()),
    );
    expect(
      await rig.rig.assets.verify(rig.rig.raw, hash),
      isFalse,
      reason: '换库之后不得把附件登记进新库',
    );
  });
}

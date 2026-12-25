import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

class _RecordingClient extends http.BaseClient {
  _RecordingClient(this._inner);

  final http.Client _inner;
  final List<String> calls = [];
  List<String>? lastExistsHashes;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    calls.add('${request.method} ${request.url.path}');
    if (request.method == 'POST' && request.url.path == '/v1/blobs/exists') {
      final bytes = await request.finalize().toBytes();
      final decoded = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      lastExistsHashes = (decoded['hashes'] as List).cast<String>();
      final replayed = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = bytes;
      return _inner.send(replayed);
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

void main() {
  test('无待推且游标已追平时跳过 blobs/exists 与 pull，增量推送只核对本批附件', () async {
    const stamp = '2026-12-25T00:00:00.000Z';
    const stamp2 = '2026-12-25T00:00:01.000Z';
    final server = FakeServer();
    final recording = _RecordingClient(server.client);
    final dir = await Directory.systemTemp.createTemp('zhixin_sync_pass1_');
    addTearDown(() async {
      recording.close();
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: recording),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'pass1@example.com',
      password: 'password123',
      code: '123456',
    );
    final rig = await openTestRig();
    addTearDown(rig.close);
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      recordFailure: (_, _, {required kind}) {},
    );
    addTearDown(sync.close);

    final h1 = AssetStore.hashBytes([1, 2, 3]);
    final h2 = AssetStore.hashBytes([4, 5, 6]);
    await rig.assets.putBytes(rig.raw, h1, Uint8List.fromList([1, 2, 3]));
    await rig.assets.putBytes(rig.raw, h2, Uint8List.fromList([4, 5, 6]));
    await rig.transactions.run(
      (txn) => txn.insertValues('material', {
        'id': 'm1',
        'title': '资料1',
        'source_kind': 'pdf',
        'source_file_hash': h1,
        'created_at': stamp,
        'updated_at': stamp,
      }),
    );
    await sync.syncNow(confirmBaseline: true);

    // 无本地待推且游标已追平：不再请求 blobs/exists 或 pull。
    recording.calls.clear();
    recording.lastExistsHashes = null;
    await sync.syncNow();
    expect(recording.calls, ['GET /v2/sync/state']);
    expect(recording.lastExistsHashes, isNull);

    // 新增一条引用 h2 的记录：只核对 h2，不重查存量 h1。
    await rig.transactions.run(
      (txn) => txn.insertValues('material', {
        'id': 'm2',
        'title': '资料2',
        'source_kind': 'pdf',
        'source_file_hash': h2,
        'created_at': stamp2,
        'updated_at': stamp2,
      }),
    );
    recording.calls.clear();
    recording.lastExistsHashes = null;
    await sync.syncNow();
    expect(recording.lastExistsHashes, [h2]);
    expect(await sync.repo.pendingCount(), 0);
  });

  test('applyPage 批量拦截待推主键冲突，acknowledge 仅移除未改动行', () async {
    const stamp = '2026-12-25T00:00:00.000Z';
    const stamp2 = '2026-12-25T00:00:02.000Z';
    final rig = await openTestRig();
    addTearDown(rig.close);
    final repo = (await Future.value(rig)).raw;
    final syncRepo = SyncService(
      account: AccountService(
        store: AccountStore(MemorySecretStore()),
        devicePreferences: DevicePreferencesStore(
          filesDir: Directory.systemTemp.path,
        ),
        syncPreferences: SyncPreferencesStore(
          filesDir: Directory.systemTemp.path,
        ),
      ),
      database: repo,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => Directory.systemTemp.path),
      clock: systemClock,
      recordFailure: (_, _, {required kind}) {},
    ).repo;

    await rig.transactions.run((txn) async {
      await txn.insertValues('tag', {
        'id': 't1',
        'name': '旧名',
        'is_pinned': 0,
        'created_at': stamp,
        'updated_at': stamp,
      });
      await txn.insertValues('tag', {
        'id': 't2',
        'name': '不变',
        'is_pinned': 0,
        'created_at': stamp,
        'updated_at': stamp,
      });
    });

    // applyPage 发现批内任意主键仍在 sync_outbox 时必须整页拒绝。
    await expectLater(
      syncRepo.applyPage(
        ServerSyncPullResult(
          head: 1,
          generation: 1,
          resetRequired: false,
          hasMore: false,
          rows: [
            SyncRowData(
              tableName: 'tag',
              rowId: 't1',
              serverSeq: 1,
              updatedAt: stamp2,
              payload: const {
                'id': 't1',
                'name': '远端',
                'target_date': null,
                'is_pinned': 0,
                'created_at': stamp,
                'updated_at': stamp2,
                'deleted_at': null,
              },
            ),
          ],
        ),
        after: 0,
        generation: 1,
        checkIdentity: () {},
      ),
      throwsA(isA<StateError>()),
    );

    final snapshot = await syncRepo.snapshot();
    // 推送期间 t1 再次被本机改写，acknowledge 只应出队未变的 t2。
    await rig.transactions.run(
      (txn) => txn.updateValues('tag', 't1', {'name': '新名'}),
    );
    await syncRepo.acknowledge(
      snapshot,
      ServerSyncPushResult(
        head: snapshot.length,
        generation: 1,
        rows: [
          for (var i = 0; i < snapshot.length; i++)
            SyncPushAckRow(
              tableName: snapshot[i].tableName,
              rowId: snapshot[i].rowId,
              accepted: true,
              serverSeq: i + 1,
            ),
        ],
      ),
      generation: 1,
      checkIdentity: () {},
    );
    final remaining = await syncRepo.pending();
    expect(remaining.map((e) => e.rowId).toList(), ['t1']);
  });
}

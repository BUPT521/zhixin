import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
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

void main() {
  test('慢附件不阻塞后续页和其他附件，中断重启只补缺件', () async {
    const stamp = '2026-12-15T00:00:00.000Z';
    final server = FakeServer();
    final dir = await Directory.systemTemp.createTemp('zhixin_asset_retry_');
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
    final user = await account.register(
      identifier: 'asset-retry@example.com',
      password: 'password123',
      code: '123456',
    );
    final id = user.session!.userId;

    final assetBytes = Uint8List.fromList([1, 2, 3, 4]);
    final assetHash = AssetStore.hashBytes(assetBytes);
    server.v2Heads[id] = 3;
    server.pullPageSize = 1;
    server.v2Rows[id] = {
      'tag|g1': {
        'table_name': 'tag',
        'row_id': 'g1',
        'server_seq': 3,
        'updated_at': stamp,
        'payload': {
          'id': 'g1',
          'name': '最后一页标签',
          'target_date': null,
          'is_pinned': 0,
          'created_at': stamp,
          'updated_at': stamp,
          'deleted_at': null,
        },
      },
      'material|doc': {
        'table_name': 'material',
        'row_id': 'doc',
        'server_seq': 1,
        'updated_at': stamp,
        'payload': {
          'id': 'doc',
          'title': '教材',
          'source_kind': 'pdf',
          'source_file_name': 'test.pdf',
          'source_file_hash': assetHash,
          'last_read_page': 1,
          'outline_json': null,
          'created_at': stamp,
          'updated_at': stamp,
          'deleted_at': null,
        },
      },
    };
    final other = Uint8List.fromList([5, 6]);
    final otherHash = AssetStore.hashBytes(other);
    final doc = server.v2Rows[id]!['material|doc']!;
    server.v2Rows[id]!['material|other'] = {
      ...doc,
      'row_id': 'other',
      'server_seq': 2,
      'payload': {
        ...doc['payload'] as Map<String, Object?>,
        'id': 'other',
        'source_file_hash': otherHash,
      },
    };
    server.blobs[id] = {assetHash: assetBytes, otherHash: other};
    final release = Completer<void>();
    server.onBlobDownload = (hash) async {
      if (hash == assetHash) {
        await release.future;
        throw const ServerProblem(code: 'unavailable', status: 503);
      }
    };

    final rig = await openTestRig();
    addTearDown(rig.close);
    SyncService openSync() => SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      recordFailure: (_, _, {required kind}) {},
    );

    final first = openSync();
    final events = <SyncProgress?>[];
    final subscription = first.progressEvents.listen(events.add);
    final ready = first.progressEvents.firstWhere(
      (event) => event?.phase == SyncPhase.downloading && event?.completed == 1,
    );
    final running = expectLater(first.syncNow(), throwsA(isA<ServerProblem>()));
    try {
      await ready.timeout(const Duration(seconds: 5));
      expect(first.syncing, isTrue);
      expect(await first.repo.rowPayload('material', 'doc'), isNotNull);
      expect(await first.repo.rowPayload('tag', 'g1'), isNotNull);
      expect((await first.repo.cursor()).lastSeq, 3);
      expect(await rig.assets.verify(rig.db, otherHash), isTrue);
      expect(
        events.any((e) => e?.bytes == other.length && e?.size == 0),
        isTrue,
      );
    } finally {
      release.complete();
      await running;
    }
    await subscription.cancel();
    expect(await first.repo.rowPayload('tag', 'g1'), isNotNull);
    expect(await first.repo.pendingAssets(), {assetHash});
    expect((await first.status()).lastSyncedAt, isNull);
    expect(first.progress, isNull);
    expect(await rig.assets.verify(rig.db, assetHash), isFalse);
    expect(server.blobDownloadAttempts, 4, reason: '慢附件失败后单独重试两次');

    server.onBlobDownload = null;
    await first.close();
    final restarted = openSync();
    addTearDown(restarted.close);
    final result = await restarted.syncNow();
    expect(result.pulledCommits, 0);
    expect(result.downloadedAssets, 1);
    expect(await restarted.repo.pendingAssets(), isEmpty);

    expect((await restarted.repo.cursor()).lastSeq, 3);
    expect(await restarted.repo.rowPayload('tag', 'g1'), isNotNull);
    final material = await restarted.repo.rowPayload('material', 'doc');
    expect(material, isNotNull);
    expect(material!['source_file_hash'], assetHash);
    expect(await rig.assets.verify(rig.db, assetHash), isTrue);
    expect(
      await rig.assets.readBytes(rig.db, assetHash),
      assetBytes,
      reason: '重启补拉之后附件应能离线打开',
    );
    expect(server.blobDownloadAttempts, 5, reason: '只重试失败的附件');
  });
}

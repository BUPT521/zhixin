// 拉取页的附件下载中断时不推进游标，重启后从同一页重试。
//
// 审查 §2.2 附件那一行要求在第一个附件中断、坏哈希或磁盘不足时保留可重试
// 位置，重启后不会出现游标已越过但离线打不开的材料。用例让第二页的附件
// 第一次下载返回 503，核对游标停在第一页末尾、第一页已提交的行保留；再新建
// SyncService 模拟重启，从同一页续拉并补上材料与附件。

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
  test('附件下载中断时游标停在本页之前，重启后从同一页重试成功', () async {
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
    server.v2Heads[id] = 2;
    // 服务端每页只返回一行，第一页没有附件，第二页的材料引用附件。
    server.pullPageSize = 1;
    server.v2Rows[id] = {
      'learning_goal|g1': {
        'table_name': 'learning_goal',
        'row_id': 'g1',
        'server_seq': 1,
        'updated_at': stamp,
        'payload': {
          'id': 'g1',
          'title': '第一页目标',
          'target_date': null,
          'created_at': stamp,
          'updated_at': stamp,
          'deleted_at': null,
        },
      },
      'material|doc': {
        'table_name': 'material',
        'row_id': 'doc',
        'server_seq': 2,
        'updated_at': stamp,
        'payload': {
          'id': 'doc',
          'goal_id': null,
          'title': '教材',
          'source_kind': 'pdf',
          'source_file_name': 'test.pdf',
          'source_file_hash': assetHash,
          'last_read_page': 1,
          'total_pages': 1,
          'outline_json': null,
          'parse_status': 'ready',
          'created_at': stamp,
          'updated_at': stamp,
          'deleted_at': null,
        },
      },
    };
    server.blobs[id] = {assetHash: assetBytes};
    // 第一次附件下载模拟连接中断；服务端只失败这一次。
    server.failBlobDownloadOnAttempt = 1;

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
    await expectLater(first.syncNow(), throwsA(isA<ServerProblem>()));

    // 第一页已经提交并保留；第二页的行与游标都不能越过附件。
    expect(await first.repo.rowPayload('learning_goal', 'g1'), isNotNull);
    expect(await first.repo.rowPayload('material', 'doc'), isNull);
    expect((await first.repo.cursor()).lastSeq, 1);
    expect(await rig.assets.verify(rig.db, assetHash), isFalse);
    expect(server.blobDownloadAttempts, 1);

    // 重启：换一个 SyncService 实例，从同一游标续拉第二页。
    await first.close();
    final restarted = openSync();
    addTearDown(restarted.close);
    await restarted.syncNow();

    expect((await restarted.repo.cursor()).lastSeq, 2);
    expect(await restarted.repo.rowPayload('learning_goal', 'g1'), isNotNull);
    final material = await restarted.repo.rowPayload('material', 'doc');
    expect(material, isNotNull);
    expect(material!['source_file_hash'], assetHash);
    expect(await rig.assets.verify(rig.db, assetHash), isTrue);
    expect(
      await rig.assets.readBytes(rig.db, assetHash),
      assetBytes,
      reason: '重启补拉之后附件应能离线打开',
    );
    expect(server.blobDownloadAttempts, 2, reason: '只重试失败页的附件');
  });
}

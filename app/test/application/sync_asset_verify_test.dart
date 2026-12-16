import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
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

/// 常规同步只校验本次拉取行引用的附件；存量缺件交给后台低频核对，
/// 这里核对两段各自只做该做的事。
void main() {
  test('常规同步不再全量核对存量附件，低频核对补回缺失文件', () async {
    final server = FakeServer();
    final dir = await Directory.systemTemp.createTemp('zhixin_asset_verify_');
    addTearDown(() async {
      server.client.close();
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
      identifier: 'assets@example.com',
      password: 'password123',
      code: '123456',
    );
    await account.setAutoSync(true);
    final userId = (await account.snapshot()).session!.userId;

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

    final bytes = Uint8List.fromList(utf8.encode('讲义的源文件内容'));
    final hash = sha256.convert(bytes).toString();
    server.blobs[userId] = {hash: bytes};
    const time = '2026-12-15T00:00:00.000Z';
    await rig.assets.putBytes(rig.raw, hash, bytes);
    await rig.transactions.run(
      (txn) => txn.insertValues('material', {
        'id': 'm1',
        'title': '讲义',
        'source_kind': 'pdf',
        'source_file_hash': hash,
        'created_at': time,
        'updated_at': time,
      }),
    );

    // 首连一轮：本机缺文件但云端有，云端回执让这一轮正常结束。
    await sync.syncNow(confirmBaseline: true);
    // 已经在首连里把行与文件同步完；删掉本机文件模拟之后发现的缺件。
    final file = await rig.assets.fileFor(rig.raw, hash);
    if (await file.exists()) await file.delete();
    server.blobDownloadAttempts = 0;
    await sync.syncNow();
    expect(server.blobDownloadAttempts, 0, reason: '常规同步不再下载存量缺件');
    expect(await rig.assets.verify(rig.raw, hash), isFalse);

    expect(await sync.verifyAssets(), 1);
    expect(server.blobDownloadAttempts, 1);
    expect(await rig.assets.verify(rig.raw, hash), isTrue);
    expect(await rig.assets.readBytes(rig.raw, hash), bytes);
  });
}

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
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

/// 常规同步只校验本次拉取行引用的附件；存量缺件交给后台低频核对，
/// 这里核对两段各自只做该做的事。
void main() {
  late FakeServer server;
  late TestRig rig;
  late SyncService sync;
  late Map<String, Uint8List> blobs;
  late int epoch;

  setUp(() async {
    epoch = 0;
    server = FakeServer();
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

    rig = await openTestRig();
    addTearDown(rig.close);
    sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      databaseEpoch: () => epoch,
      recordFailure: (_, _, {required kind}) {},
    );
    addTearDown(sync.close);

    blobs = server.blobs[userId] = {};
    const time = '2026-12-15T00:00:00.000Z';
    for (var i = 1; i <= 3; i++) {
      final bytes = Uint8List.fromList(utf8.encode('讲义的源文件内容$i'));
      final hash = sha256.convert(bytes).toString();
      blobs[hash] = bytes;
      await rig.assets.putBytes(rig.raw, hash, bytes);
      await rig.transactions.run(
        (txn) => txn.insertValues('material', {
          'id': 'm$i',
          'title': '讲义$i',
          'source_kind': 'pdf',
          'source_file_hash': hash,
          'created_at': time,
          'updated_at': time,
        }),
      );
    }
    await sync.syncNow(confirmBaseline: true);
    for (final hash in blobs.keys) {
      await (await rig.assets.fileFor(rig.raw, hash)).delete();
    }
    server.blobDownloadAttempts = 0;
  });

  test('常规同步不再全量核对存量附件，低频核对补回缺失文件', () async {
    await sync.syncNow();
    expect(server.blobDownloadAttempts, 0, reason: '常规同步不再下载存量缺件');
    expect(await sync.verifyAssets(), blobs.length);
    expect(server.blobDownloadAttempts, blobs.length);
    for (final entry in blobs.entries) {
      expect(await rig.assets.readBytes(rig.raw, entry.key), entry.value);
    }
  });

  test('并发下载先遇到缺件再遇到服务中断，仍按瞬时失败重试', () async {
    await rig.transactions.run((txn) async {
      for (final hash in blobs.keys) {
        await txn.executor.writeGenerated(
          (db) => db.saveAppMetadata('sync_asset_$hash', hash, txn.stamp),
        );
      }
    });
    final attempts = <String>[];
    server.onBlobDownload = (hash) async {
      attempts.add(hash);
      // 前两件 404 不重试，第三件的 503 应单独重试两次。
      if (attempts.length < 3) {
        throw const ServerProblem(code: 'not_found', status: 404);
      }
      throw const ServerProblem(code: 'unavailable', status: 503);
    };
    await expectLater(
      sync.syncNow(),
      throwsA(isA<ServerProblem>().having((e) => e.status, 'status', 503)),
    );
    expect(attempts.take(3), unorderedEquals(blobs.keys));
    expect(attempts.skip(3), [attempts[2], attempts[2]]);
    expect(await sync.repo.pendingAssets(), blobs.keys.toSet());

    server.onBlobDownload = null;
    expect((await sync.syncNow()).downloadedAssets, blobs.length);
    expect(await sync.repo.pendingAssets(), isEmpty);
  });

  test('单件失败仍保存其余原件，下次核对只补失败的一件', () async {
    final attempts = <String>[];
    server.onBlobDownload = (hash) async => attempts.add(hash);
    server.failBlobDownloadOnAttempt = 2;
    await expectLater(
      sync.verifyAssets(),
      throwsA(isA<ServerProblem>().having((e) => e.status, 'status', 503)),
    );
    expect(attempts, unorderedEquals(blobs.keys));
    final failed = attempts[1];
    for (final hash in blobs.keys) {
      expect(await rig.assets.verify(rig.raw, hash), hash != failed);
    }
    attempts.clear();
    expect(await sync.verifyAssets(), 1);
    expect(attempts, [failed]);
    expect(await rig.assets.readBytes(rig.raw, failed), blobs[failed]);
  });

  test('暂停期间不启动核对，首件下载期间换库后不再请求旧清单', () async {
    await sync.withSyncPaused(() async {
      expect(await sync.verifyAssets(), 0);
    });
    expect(server.blobDownloadAttempts, 0);
    server.onBlobDownload = (_) async {
      epoch++;
    };
    await expectLater(
      sync.verifyAssets(),
      throwsA(isA<SyncDatabaseReplaced>()),
    );
    expect(server.blobDownloadAttempts, 1);
    for (final hash in blobs.keys) {
      expect(await rig.assets.verify(rig.raw, hash), isFalse);
    }
  });

  test('断网时立即停止核对并保留已下载的原件', () async {
    final attempts = <String>[];
    server.onBlobDownload = (hash) async {
      attempts.add(hash);
      if (attempts.length == 2) throw const ServerProblem.offline('断网');
    };
    await expectLater(sync.verifyAssets(), throwsA(isA<ServerProblem>()));
    expect(attempts, hasLength(2));
    expect(await rig.assets.verify(rig.raw, attempts.first), isTrue);
  });
}

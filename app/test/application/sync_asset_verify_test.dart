import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/domain/models/backup_error.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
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
  var networkAllowed = true;
  var metered = false;

  setUp(() async {
    epoch = 0;
    networkAllowed = true;
    metered = false;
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
      networkAllowed: () => networkAllowed,
      isUnmetered: () async => !metered,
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

  Future<DataPackageService> backupService() async {
    await sync.account.setAutoSync(false);
    final path = '${rig.filesDir}/source.db';
    await rig.raw.execute('VACUUM INTO ?', [path]);
    return DataPackageService(
      dbPath: path,
      filesDir: rig.filesDir,
      schemaVersion: zhixinSchemaVersion,
      appVersion: 'test',
    );
  }

  test('本地备份只补快照缺件，包含按需和排队中的原件，补齐后可以离线导出', () async {
    final packages = await backupService();
    final target = '${rig.filesDir}/backup.zip';
    await sync.transfers.configure(onDemand: true);
    final local = blobs.keys.first;
    await rig.assets.putBytes(rig.raw, local, blobs[local]!);
    final pending = blobs.keys.last;
    await sync.repo.queueAsset(pending, () {});
    final attempted = <String>[];
    server.onBlobDownload = (hash) async => attempted.add(hash);
    final cursor = await sync.repo.cursor();
    await packages.exportPackageTo(
      target,
      fetchMissing: sync.backupAssetFetcher(),
    );
    expect(attempted, unorderedEquals(blobs.keys.where((h) => h != local)));
    expect(await sync.repo.pendingAssets(), isEmpty);
    expect(await sync.repo.cursor(), cursor);
    expect(sync.transfers.onDemand, isTrue);
    final inspected = await packages.inspectPackageFile(target);
    try {
      expect(
        inspected.assets.values.map((asset) => asset.sha256),
        unorderedEquals(blobs.keys),
      );
    } finally {
      await inspected.dispose();
    }
    networkAllowed = false;
    await packages.exportPackageTo(
      target,
      fetchMissing: (_) async => fail('原件已齐全'),
    );
    expect(attempted, hasLength(2));
  });

  test('云端仍缺一件时只提示剩余数量，保留旧包和补回的文件，重试只取缺件', () async {
    final packages = await backupService();
    final target = File('${rig.filesDir}/backup.zip');
    await target.writeAsString('旧包');
    final missing = blobs.keys.last;
    final attempts = <String>[];
    server.onBlobDownload = (hash) async {
      attempts.add(hash);
      if (hash == missing) {
        throw const ServerProblem(code: 'not_found', status: 404);
      }
    };
    Future<void> export() => packages.exportPackageTo(
      target.path,
      fetchMissing: sync.backupAssetFetcher(),
    );
    await expectLater(
      export(),
      throwsA(
        isA<BackupException>().having(
          (e) => e.message,
          '提示',
          allOf(contains('本机缺少 1 个附件'), contains('原设备')),
        ),
      ),
    );
    expect(await target.readAsString(), '旧包');
    expect(attempts, unorderedEquals(blobs.keys));
    attempts.clear();
    server.onBlobDownload = (hash) async => attempts.add(hash);
    await export();
    expect(attempts, [missing]);
  });

  test('导出缺件时遵守联网授权、计费网络限制和暂停取消，不得继续旧库的下载', () async {
    final packages = await backupService();
    Future<void> expectBlocked(String hint) async {
      await expectLater(
        packages.exportPackage(fetchMissing: sync.backupAssetFetcher()),
        throwsA(
          isA<BackupException>().having((e) => e.message, '提示', contains(hint)),
        ),
      );
      expect(server.blobDownloadAttempts, 0);
    }

    networkAllowed = false;
    await expectBlocked('允许联网');
    networkAllowed = true;
    metered = true;
    await sync.transfers.configure(wifiOnly: true);
    await expectBlocked('Wi-Fi');
    metered = false;
    for (final hash in blobs.keys) {
      await sync.repo.queueAsset(hash, () {});
    }
    await sync.transfers.refresh();
    await sync.transfers.pause(blobs.keys.first);
    await sync.transfers.cancel(blobs.keys.last);
    await expectLater(
      packages.exportPackage(fetchMissing: sync.backupAssetFetcher()),
      throwsA(
        isA<BackupException>().having(
          (e) => e.message,
          '提示',
          contains('本机缺少 2 个附件'),
        ),
      ),
    );
    expect(server.blobDownloadAttempts, 1);
    expect(
      sync.transfers.item(blobs.keys.first)?.state,
      AttachmentState.paused,
    );
    expect(
      sync.transfers.item(blobs.keys.last)?.state,
      AttachmentState.cancelled,
    );
    final fetch = sync.backupAssetFetcher();
    epoch++;
    await expectLater(
      fetch(blobs.keys.toSet()),
      throwsA(isA<SyncDatabaseReplaced>()),
    );
    expect(server.blobDownloadAttempts, 1);
  });

  test('只写待办时不核对存量教材附件', () async {
    final before = server.blobExistsRequests;
    await rig.transactions.run(
      (txn) => txn.insertValues('plan_item', {'id': 'one', 'title': '先写待办'}),
    );
    await sync.syncNow();
    expect(server.blobExistsRequests, before);
    expect(await sync.repo.pendingCount(), 0);
  });

  test('新待办无需等待在途附件上传完成', () async {
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final hash = sha256.convert(bytes).toString();
    await rig.assets.putBytes(rig.raw, hash, bytes);
    await rig.transactions.run(
      (txn) => txn.insertValues('material', {
        'id': 'slow',
        'title': '新资料',
        'source_kind': 'pdf',
        'source_file_hash': hash,
      }),
    );
    final gate = Completer<void>();
    server.delayBlobUpload = gate.future;
    final job = sync.syncNow();
    Future<void> until(bool Function() done) async {
      final end = DateTime.now().add(const Duration(seconds: 10));
      while (!done()) {
        if (DateTime.now().isAfter(end)) fail('等待服务器请求超时');
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    try {
      await until(() => server.blobUploadAttempts > 0);
      await rig.transactions.run(
        (txn) => txn.insertValues('plan_item', {'id': 'quick', 'title': '复习'}),
      );
      await sync.schedule(delay: Duration.zero);
      await until(
        () => server.v2Rows.values.single.containsKey('plan_item|quick'),
      );
      expect(server.v2Rows.values.single.containsKey('material|slow'), isFalse);
    } finally {
      gate.complete();
      await job;
    }
    expect(await sync.repo.pendingCount(), 0);
  });

  test('相同游标仍能发现正文差异，检查不写游标，也不改写本机', () async {
    await sync.verifyAssets();
    expect(await sync.audit(), contains('业务记录一致'));
    final before = await sync.repo.cursor();
    final row = server.v2Rows.values.single['material|m1']!;
    (row['payload'] as Map)['title'] = '同游标异文';
    expect(await sync.audit(), contains('material/m1'));
    expect(await sync.repo.cursor(), before);
    expect((await sync.repo.rowPayload('material', 'm1'))!['title'], '讲义1');
  });

  test('离线记忆正文被其他设备覆盖后可找回，重复接收不重复保存', () async {
    await rig.transactions.run(
      (txn) => txn.insertValues('memory', {'id': 'memo', 'content': '原文'}),
    );
    await sync.syncNow();
    await rig.transactions.run(
      (txn) => txn.updateValues('memory', 'memo', {'content': '本机写下的正文'}),
    );
    final user = server.v2Rows.keys.single;
    final row = server.v2Rows[user]!['memory|memo']!;
    final stamp = DateTime.now()
        .toUtc()
        .add(const Duration(minutes: 1))
        .toIso8601String();
    row['server_seq'] = server.v2Heads[user] = server.v2HeadOf(user) + 1;
    row['updated_at'] = stamp;
    (row['payload'] as Map<String, Object?>).addAll({
      'content': '另一个版本',
      'updated_at': stamp,
    });
    await sync.syncNow();
    expect((await sync.repo.rowPayload('memory', 'memo'))!['content'], '另一个版本');
    expect((await sync.repo.drafts()).single.text, '本机写下的正文');
    await sync.syncNow();
    expect(await sync.repo.drafts(), hasLength(1));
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

  test('后台核对发现的缺件在按需模式下保留，刷新后仍可单独下载', () async {
    await sync.account.setAutoSync(false);
    await sync.transfers.configure(onDemand: true);
    expect(await sync.verifyAssets(), 0);
    expect(server.blobDownloadAttempts, 0);
    await sync.transfers.refresh();
    final hash = blobs.keys.first;
    expect(sync.transfers.item(hash)?.state, AttachmentState.waiting);
    await sync.transfers.resume(hash);
    expect(server.blobDownloadAttempts, 1);
    expect(await rig.assets.readBytes(rig.raw, hash), blobs[hash]);
    expect(await sync.repo.pendingAssets(), blobs.keys.toSet()..remove(hash));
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

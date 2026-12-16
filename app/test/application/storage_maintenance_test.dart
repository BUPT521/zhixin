import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/telemetry.dart';
import '../support/ui_harness.dart';

void main() {
  setUp(useFakeSecureStorage);

  test('启动维护回收过期原件与到期回执，保留在用附件并补建缓存', () async {
    final now = DateTime.utc(2026, 12, 16, 12);
    final dir = await Directory.systemTemp.createTemp(
      'zhixin_storage_maintenance_',
    );
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await disableTelemetryForTests(dir.path);

    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    final composition = AppComposition(
      clock: () => now,
      dataVersion: dataVersion,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
    );
    addTearDown(composition.close);
    await composition.initialize();

    final liveBytes = Uint8List.fromList([1, 2, 3]);
    final expiredBytes = Uint8List.fromList([4, 5, 6]);
    final liveHash = AssetStore.hashBytes(liveBytes);
    final expiredHash = AssetStore.hashBytes(expiredBytes);
    for (final (hash, bytes) in [
      (liveHash, liveBytes),
      (expiredHash, expiredBytes),
    ]) {
      await composition.assets.putBytes(composition.db, hash, bytes);
      final file = await composition.assets.fileFor(composition.db, hash);
      // 宽限期按文件修改时间判断，统一回拨到一天以前。
      await file.setLastModified(now.subtract(const Duration(hours: 25)));
    }

    await insertRow(composition.db, 'question', {
      'id': 'q-live',
      'stem': '在用的题目',
      'image_hashes_json': jsonEncode([liveHash]),
      'created_at': formatDateTime(now),
      'updated_at': formatDateTime(now),
    });
    await insertRow(composition.db, 'question', {
      'id': 'q-expired',
      'stem': '过了保留期的题目',
      'image_hashes_json': jsonEncode([expiredHash]),
      'created_at': formatDateTime(now.subtract(const Duration(days: 60))),
      'updated_at': formatDateTime(now.subtract(const Duration(days: 40))),
      'deleted_at': formatDateTime(now.subtract(const Duration(days: 40))),
    });

    final expiredReceipt = await composition.receipts.create(
      actionKind: 'test',
      summary: '已经过期的回执',
      undoPayloadJson: '{}',
      expiresAt: now.subtract(const Duration(hours: 1)),
    );
    final activeReceipt = await composition.receipts.create(
      actionKind: 'test',
      summary: '仍然有效的回执',
      undoPayloadJson: '{}',
      expiresAt: now.add(const Duration(hours: 1)),
    );

    await composition.maintenance.maintainAttachments();

    final objects = {
      for (final row in await selectRows(composition.db, 'asset_object'))
        row['hash'] as String,
    };
    expect(objects, contains(liveHash));
    expect(objects, isNot(contains(expiredHash)));

    final liveFile = await composition.assets.fileFor(composition.db, liveHash);
    final expiredFile = await composition.assets.fileFor(
      composition.db,
      expiredHash,
    );
    expect(await liveFile.exists(), isTrue);
    expect(await expiredFile.exists(), isFalse);

    expect(await composition.receipts.byId(expiredReceipt), isNull);
    expect(await composition.receipts.byId(activeReceipt), isNotNull);

    final cache = composition.attachmentCache;
    expect(await File(cache.pathFor(liveHash)).exists(), isTrue);
    expect(await File(cache.pathFor(expiredHash)).exists(), isFalse);

    // 再跑一次不会重复删除，也不再触发缓存重建。
    await composition.maintenance.maintainAttachments();
    expect(await expiredFile.exists(), isFalse);
  });

  test('长期运行时按间隔补跑回收，不必重启应用', () async {
    final now = DateTime.utc(2026, 12, 16, 12);
    final dir = await Directory.systemTemp.createTemp(
      'zhixin_periodic_maintenance_',
    );
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await disableTelemetryForTests(dir.path);

    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    final composition = AppComposition(
      clock: () => now,
      dataVersion: dataVersion,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
      attachmentMaintenanceInterval: const Duration(milliseconds: 40),
    );
    addTearDown(composition.close);
    await composition.initialize();

    // 启动之后才出现的孤立原件：没有数据库引用，且已过宽限期。
    final orphan = await composition.assets.fileFor(
      composition.db,
      AssetStore.hashBytes(Uint8List.fromList([7, 7])),
    );
    await orphan.parent.create(recursive: true);
    await orphan.writeAsBytes([7, 7]);
    await orphan.setLastModified(now.subtract(const Duration(hours: 25)));

    var removed = false;
    for (var round = 0; round < 300; round++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (!await orphan.exists()) {
        removed = true;
        break;
      }
    }
    expect(removed, isTrue, reason: '周期维护应回收启动后才出现的孤立原件');

    // 关闭之后周期任务停止，再放的孤立原件不再被回收。
    await composition.close();
    final late = await composition.assets.fileFor(
      composition.db,
      AssetStore.hashBytes(Uint8List.fromList([8, 8])),
    );
    await late.parent.create(recursive: true);
    await late.writeAsBytes([8, 8]);
    await late.setLastModified(now.subtract(const Duration(hours: 25)));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await late.exists(), isTrue);
  });
}

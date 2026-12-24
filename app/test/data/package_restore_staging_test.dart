import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/backup_manifest.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/backup/restore_journal.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/restore_inspection.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

/// 路径交接之后，预检只把已校验的库与附件留在隔离暂存目录，不再返回字节。
/// 这里固定取消、坏包、路径越界、暂存写入失败、恢复前复验与原库回滚的关系。
Future<({File package, String hash, Uint8List payload})> _exportPackage(
  Directory dir,
) async {
  final payload = Uint8List.fromList(
    List<int>.generate(4096, (index) => (index * 17 + 3) % 256),
  );
  final hash = AssetStore.hashBytes(payload);
  final dbPath = p.join(dir.path, 'zhixin.db');
  final db = await openZhixinDatabase(path: dbPath);
  try {
    await AssetStore(filesDir: dir.path).putBytes(db, hash, payload);
    await insertRow(db, 'material', {
      'id': 'mat-staging',
      'title': '暂存路径测试材料',
      'source_kind': 'pdf',
      'source_file_hash': hash,
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    final output = Directory(p.join(dir.path, 'out'));
    await output.create();
    final target = File(p.join(output.path, 'package.zip'));
    await DataPackageService(
      filesDir: dir.path,
      dbPath: dbPath,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    ).exportPackageTo(target.path);
    return (package: target, hash: hash, payload: payload);
  } finally {
    await db.close();
  }
}

DataPackageService _service(
  Directory dir, {
  String? dbPath,
  Future<Directory> Function()? createStagingDirectory,
  DateTime Function()? clock,
}) => DataPackageService(
  filesDir: dir.path,
  dbPath: dbPath ?? p.join(dir.path, 'zhixin.db'),
  appVersion: 'test',
  schemaVersion: zhixinSchemaVersion,
  createStagingDirectory: createStagingDirectory,
  clock: clock ?? systemClock,
);

void main() {
  test('按路径预检把库与附件留在隔离目录，取消确认后 dispose 清理', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_stage_path_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final exported = await _exportPackage(dir);
    final packageLength = await exported.package.length();

    final inspection = await _service(dir)
        .inspectPackageFile(exported.package.path);
    final stage = Directory(inspection.stagingDirectory);
    expect(await stage.exists(), isTrue);
    expect(p.basename(stage.path), startsWith(restoreStagingPrefix));
    expect(p.isWithin(stage.path, inspection.databasePath), isTrue);
    expect(inspection.databaseByteLength, greaterThan(0));
    expect(
      inspection.databaseByteLength,
      await File(inspection.databasePath).length(),
    );
    expect(inspection.assets, hasLength(1));
    final asset = inspection.assets.values.single;
    expect(asset.relativePath, contains(exported.hash));
    expect(asset.sha256, exported.hash);
    expect(asset.bytes, exported.payload.length);
    expect(p.isWithin(stage.path, asset.stagedPath), isTrue);
    expect(await File(asset.stagedPath).readAsBytes(), exported.payload);
    expect(inspection.rowCount, greaterThan(0));
    expect(await exported.package.length(), packageLength);
    expect(
      await exported.package.exists(),
      isTrue,
      reason: '预检的暂存目录与调用方选择的原文件分开',
    );

    // 确认框取消之后调用方只清理自己的预检产物；重复清理不报错。
    await inspection.dispose();
    expect(await stage.exists(), isFalse);
    await inspection.dispose();
    expect(await exported.package.exists(), isTrue);
  });

  test('坏包与截断的包在预检失败后清理隔离暂存目录', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_stage_bad_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final created = <Directory>[];
    Future<Directory> newStaging() async {
      final stage = await Directory.systemTemp.createTemp(
        '${restoreStagingPrefix}bad_',
      );
      created.add(stage);
      return stage;
    }

    final service = _service(dir, createStagingDirectory: newStaging);
    final notZip = File(p.join(dir.path, 'not-a-package.zip'));
    await notZip.writeAsBytes(
      Uint8List.fromList(List<int>.generate(128, (index) => index)),
      flush: true,
    );
    await expectLater(
      service.inspectPackageFile(notZip.path),
      throwsA(isA<BackupException>()),
    );

    final exported = await _exportPackage(dir);
    final bytes = await exported.package.readAsBytes();
    final truncated = File(p.join(dir.path, 'truncated.zip'));
    await truncated.writeAsBytes(
      bytes.sublist(0, bytes.length ~/ 2),
      flush: true,
    );
    await expectLater(
      service.inspectPackageFile(truncated.path),
      throwsA(isA<BackupException>()),
    );

    expect(created, hasLength(2));
    for (final stage in created) {
      expect(await stage.exists(), isFalse, reason: '失败的预检不留暂存目录');
    }
  });

  test('预检拒绝越出暂存目录的附件路径，不写目录外文件', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_stage_slip_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final hash = List.filled(64, 'a').join();
    final escapedName =
        'zhixin_escape_${DateTime.now().microsecondsSinceEpoch}';
    final badName = 'assets/aa/../../../$escapedName.txt';
    final escaped = File(p.join(Directory.systemTemp.path, '$escapedName.txt'));
    addTearDown(() async {
      if (await escaped.exists()) await escaped.delete();
    });
    final manifest = BackupManifest(
      schemaVersion: zhixinSchemaVersion,
      appVersion: 'test',
      exportedAt: DateTime.utc(2026, 12, 16).toIso8601String(),
      assetCount: 1,
      assets: {badName: hash},
    );
    final archive = Archive()
      ..addFile(
        ArchiveFile.bytes(
          manifestEntryName,
          utf8.encode(jsonEncode(manifest.toJson())),
        ),
      )
      ..addFile(ArchiveFile.bytes(dbEntryName, Uint8List.fromList([1, 2, 3])))
      ..addFile(ArchiveFile.bytes(badName, Uint8List.fromList([4, 5, 6])));
    final package = File(p.join(dir.path, 'slip.zip'));
    await package.writeAsBytes(ZipEncoder().encodeBytes(archive), flush: true);

    late Directory stage;
    final service = _service(
      dir,
      createStagingDirectory: () async {
        stage = await Directory.systemTemp.createTemp(
          '${restoreStagingPrefix}slip_',
        );
        return stage;
      },
    );
    await expectLater(
      service.inspectPackageFile(package.path),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('附件路径或清单不合法'),
        ),
      ),
    );
    expect(await escaped.exists(), isFalse);
    expect(await stage.exists(), isFalse);
  });

  test('暂存附件写入失败时按磁盘不足说明并清理半成品', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_stage_full_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final exported = await _exportPackage(dir);
    late Directory stage;
    final service = _service(
      dir,
      createStagingDirectory: () async {
        stage = await Directory.systemTemp.createTemp(
          '${restoreStagingPrefix}full_',
        );
        await Directory(p.join(stage.path, assetsEntryDir)).create();
        // 用同名文件占住附件分桶目录，让解压该附件时发生写文件失败。
        await File(
          p.join(stage.path, assetsEntryDir, exported.hash.substring(0, 2)),
        ).writeAsBytes(Uint8List.fromList([0]), flush: true);
        return stage;
      },
    );

    await expectLater(
      service.inspectPackageFile(exported.package.path),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('磁盘空间不足'),
        ),
      ),
    );
    expect(await stage.exists(), isFalse);
  });

  test('空间关闭时中止预检清理，下轮只继续清理符合暂存命名的目录', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_sweep_stop_');
    addTearDown(() => dir.delete(recursive: true));
    final temp = await dir.createTemp('temp_');
    final stages = [
      await temp.createTemp(restoreStagingPrefix),
      await temp.createTemp('${restoreStagingPrefix}bytes_'),
    ];
    final unrelated = Directory(
      p.join(temp.path, '${restoreStagingPrefix}user_files'),
    );
    await unrelated.create();
    final service = _service(
      dir,
      clock: () => DateTime.now().add(const Duration(days: 2)),
    );
    final removed = await service.cleanStaleStagingDirectories(
      root: temp,
      shouldStop: () => stages.any((stage) => !stage.existsSync()),
    );
    expect(removed, 1);
    expect(stages.where((stage) => stage.existsSync()), hasLength(1));
    expect(await service.cleanStaleStagingDirectories(root: temp), 1);
    expect(await unrelated.exists(), isTrue);
  });

  test('启动清理只删除过期的暂存目录，刚创建的不删', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_stage_sweep_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final now = DateTime.now();
    final stale = await Directory(
      p.join(dir.path, '${restoreStagingPrefix}stale'),
    ).create(recursive: true);
    final unrelated = await Directory(p.join(dir.path, 'zhixin_other_temp'))
        .create(recursive: true);

    // 启动时钟往后推两天：两天前留下的暂存目录算残留。
    final staleRemoved = await _service(
      dir,
      clock: () => now.add(const Duration(hours: 48)),
    ).cleanStaleStagingDirectories(root: dir);
    expect(staleRemoved, 1);
    expect(await stale.exists(), isFalse, reason: '超过一天的残留被删除');
    expect(await unrelated.exists(), isTrue, reason: '不碰其他前缀的临时目录');

    // 按当前时刻启动：刚创建的暂存目录保留，留给正在进行的预检。
    final fresh = await Directory(
      p.join(dir.path, '${restoreStagingPrefix}fresh'),
    ).create(recursive: true);
    final freshRemoved = await _service(
      dir,
      clock: () => now,
    ).cleanStaleStagingDirectories(root: dir);
    expect(freshRemoved, 0);
    expect(await fresh.exists(), isTrue, reason: '刚创建的暂存目录保留');
  });

  test('恢复前复验暂存附件与暂存库，改坏后拒绝恢复且原数据不动', () async {
    final sourceDir = await Directory.systemTemp.createTemp(
      'zhixin_stage_tamper_src_',
    );
    final targetDir = await Directory.systemTemp.createTemp(
      'zhixin_stage_tamper_dst_',
    );
    addTearDown(() async {
      if (await sourceDir.exists()) await sourceDir.delete(recursive: true);
      if (await targetDir.exists()) await targetDir.delete(recursive: true);
    });
    final exported = await _exportPackage(sourceDir);
    final targetPath = p.join(targetDir.path, 'zhixin.db');
    final targetDb = await openZhixinDatabase(path: targetPath);
    addTearDown(targetDb.close);
    await insertRow(targetDb, 'material', {
      'id': 'mat-before',
      'title': '恢复前的材料',
      'source_kind': 'pdf',
      'created_at': '2026-12-16 09:00:00',
      'updated_at': '2026-12-16 09:00:00',
    });
    await targetDb.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    final sourceService = _service(sourceDir);
    final targetService = _service(targetDir, dbPath: targetPath);

    final assetInspection = await sourceService.inspectPackageFile(
      exported.package.path,
    );
    final assetStage = Directory(assetInspection.stagingDirectory);
    final stagedAsset = File(assetInspection.assets.values.single.stagedPath);
    // 保持长度不变，只改内容，确认拒绝来自恢复前的哈希复验而不是大小检查。
    await stagedAsset.writeAsBytes(
      Uint8List(exported.payload.length),
      flush: true,
    );
    await expectLater(
      targetService.restorePackage(
        assetInspection,
        currentDb: targetDb,
        openDb: () => openZhixinDatabase(path: targetPath),
      ),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('暂存附件不完整'),
        ),
      ),
    );
    expect(await assetStage.exists(), isFalse);
    expect(
      (await selectRows(targetDb, 'material')).map((row) => row['title']),
      ['恢复前的材料'],
    );
    expect(await File('$targetPath.incoming').exists(), isFalse);
    expect(await RestoreJournal(targetDir.path).read(), isNull);

    final databaseInspection = await sourceService.inspectPackageFile(
      exported.package.path,
    );
    final databaseStage = Directory(databaseInspection.stagingDirectory);
    await File(databaseInspection.databasePath).writeAsBytes(
      Uint8List(databaseInspection.databaseByteLength),
      flush: true,
    );
    await expectLater(
      targetService.restorePackage(
        databaseInspection,
        currentDb: targetDb,
        openDb: () => openZhixinDatabase(path: targetPath),
      ),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('暂存数据库不完整'),
        ),
      ),
    );
    expect(await databaseStage.exists(), isFalse);
    expect(
      (await selectRows(targetDb, 'material')).map((row) => row['title']),
      ['恢复前的材料'],
    );
    expect(await File('$targetPath.incoming').exists(), isFalse);
  });
}

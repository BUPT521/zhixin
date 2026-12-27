import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/backup_manifest.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/restore_inspection.dart';
import 'package:zhixin/domain/rules/package_budget.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

/// 导出与恢复的失败路径：预算拒绝、坏包、缺附件、阶段记录写不进去，以及恢复
/// 后行数不足时退回原数据；这些失败都不能改动当前库，也不能留下半成品。
Future<File> _exportPackage(Directory dir) async {
  final payload = Uint8List.fromList(
    List<int>.generate(2048, (index) => (index * 31 + 7) % 256),
  );
  final hash = AssetStore.hashBytes(payload);
  final dbPath = p.join(dir.path, 'zhixin.db');
  final db = await openZhixinDatabase(path: dbPath);
  try {
    await AssetStore(filesDir: dir.path).putBytes(db, hash, payload);
    await insertRow(db, 'material', {
      'id': 'mat-package',
      'title': '包内材料',
      'source_kind': 'pdf',
      'source_file_hash': hash,
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    final output = Directory(p.join(dir.path, 'out'));
    await output.create();
    final target = File(p.join(output.path, 'package.zip'));
    await _service(dir).exportPackageTo(target.path);
    return target;
  } finally {
    await db.close();
  }
}

DataPackageService _service(
  Directory dir, {
  String? dbPath,
  PackageBudget budget = const PackageBudget(),
}) => DataPackageService(
  filesDir: dir.path,
  dbPath: dbPath ?? p.join(dir.path, 'zhixin.db'),
  appVersion: 'test',
  schemaVersion: zhixinSchemaVersion,
  budget: budget,
);

Uint8List _zip(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.addFile(ArchiveFile.bytes(entry.key, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

({Map<String, Object?> manifest, Map<String, List<int>> entries}) _unpack(
  List<int> bytes,
) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final entries = <String, List<int>>{};
  for (final file in archive.files) {
    entries[file.name] = file.content;
  }
  return (
    manifest: jsonDecode(
      utf8.decode(entries[manifestEntryName]!),
    ) as Map<String, Object?>,
    entries: entries,
  );
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_package_fail_');
  });

  tearDown(() async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上句柄稍后释放，清理报错不影响断言。
    }
  });

  test('导出超过整包上限时按小预算拒绝，不留半成品', () async {
    final package = await _exportPackage(dir);
    final output = Directory(p.join(dir.path, 'budget'));
    await output.create();
    final target = File(p.join(output.path, 'too-big.zip'));

    await expectLater(
      _service(
        dir,
        budget: const PackageBudget(maxPackageBytes: 100),
      ).exportPackageTo(target.path),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('超过本机接收的上限'),
        ),
      ),
    );
    expect(target.existsSync(), isFalse);
    expect(File('${target.path}.partial').existsSync(), isFalse);
    expect(await output.list().isEmpty, isTrue);
    expect(package.existsSync(), isTrue, reason: '已经导出的包不受影响');
  });

  test('预检在解压之前按整包大小拒绝，并清理暂存目录', () async {
    final package = await _exportPackage(dir);
    final created = <Directory>[];
    Future<Directory> newStaging() async {
      final stage = await Directory.systemTemp.createTemp(
        '${restoreStagingPrefix}budget_',
      );
      created.add(stage);
      return stage;
    }

    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: p.join(dir.path, 'zhixin.db'),
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
      budget: const PackageBudget(maxPackageBytes: 10),
      createStagingDirectory: newStaging,
    );
    await expectLater(
      service.inspectPackageFile(package.path),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('超过本机接收的上限'),
        ),
      ),
    );
    expect(created, hasLength(1));
    expect(created.single.existsSync(), isFalse);
  });

  test('阅读页只允许已知附件扩展名，同一哈希不能以两个路径恢复', () async {
    final package = await _exportPackage(dir);
    final (:manifest, :entries) = _unpack(await package.readAsBytes());
    final assets = manifest['assets'] as Map;
    final name = assets.keys.single as String;
    final hash = assets[name] as String;
    expect(name, endsWith('.pdf'));
    final base = name.substring(0, name.length - 4);
    final data = entries.remove(name)!;
    for (final paths in [
      ['$base.html'],
      ['$base.pdf', base],
    ]) {
      final altered = {
        ...manifest,
        'asset_count': paths.length,
        'assets': {for (final path in paths) path: hash},
      };
      final bytes = _zip({
        ...entries,
        manifestEntryName: utf8.encode(jsonEncode(altered)),
        for (final path in paths) path: data,
      });
      await expectLater(
        _service(dir).inspectPackage(bytes),
        throwsA(
          isA<BackupException>().having(
            (e) => e.message,
            'message',
            contains('附件路径'),
          ),
        ),
      );
    }
  });

  test('预检逐项计入同名目录，恰好达到条目上限时仍可读取', () async {
    final package = await _exportPackage(dir);
    final valid = _unpack(await package.readAsBytes());
    final output = OutputMemoryStream();
    final encoder = ZipEncoder()..startEncode(output);
    encoder.add(ArchiveFile.directory('assets/'));
    encoder.add(ArchiveFile.directory('assets/'));
    for (final entry in valid.entries.entries) {
      encoder.add(ArchiveFile.bytes(entry.key, entry.value));
    }
    encoder.endEncode();
    final bytes = output.getBytes();
    final count = valid.entries.length + 2;
    await expectLater(
      _service(
        dir,
        budget: PackageBudget(maxEntries: count - 1),
      ).inspectPackage(bytes),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('条目数上限 ${count - 1}'),
        ),
      ),
    );
    final inspection = await _service(
      dir,
      budget: PackageBudget(maxEntries: count),
    ).inspectPackage(bytes);
    addTearDown(inspection.dispose);
    expect(inspection.assets, hasLength(1));
  });

  test('同名清单即使最后一份有效也拒绝预检', () async {
    final package = await _exportPackage(dir);
    final valid = _unpack(await package.readAsBytes());
    // 直接逐条写入，避免 Archive.addFile 在编码之前就合并同名条目。
    final output = OutputMemoryStream();
    final encoder = ZipEncoder()..startEncode(output);
    encoder.add(ArchiveFile.bytes(manifestEntryName, utf8.encode('{}')));
    for (final entry in valid.entries.entries) {
      encoder.add(ArchiveFile.bytes(entry.key, entry.value));
    }
    encoder.endEncode();

    await expectLater(
      _service(dir).inspectPackage(output.getBytes()),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          '数据包包含重复条目：$manifestEntryName',
        ),
      ),
    );
  });

  test('清单不是对象时说明清单无法读取', () async {
    final broken = File(p.join(dir.path, 'bad-manifest.zip'));
    await broken.writeAsBytes(
      _zip({
        manifestEntryName: utf8.encode('[1,2,3]'),
        dbEntryName: [1, 2, 3],
      }),
      flush: true,
    );

    await expectLater(
      _service(dir).inspectPackageFile(broken.path),
      throwsA(
        isA<BackupException>()
            .having((error) => error.message, 'message', '备份清单不完整，无法读取。')
            .having(
              (error) => error.detail,
              'detail',
              contains('manifest.json 不是对象'),
            ),
      ),
    );
  });

  test('包里少了清单列出的附件时拒绝', () async {
    final package = await _exportPackage(dir);
    final unpacked = _unpack(await package.readAsBytes());
    final entries = {
      for (final entry in unpacked.entries.entries)
        if (!entry.key.startsWith(assetsEntryDir)) entry.key: entry.value,
    };
    // 清单仍记着一个附件，压缩包里已经删掉：按备份缺少附件拒绝。
    expect((unpacked.manifest['asset_count'] as int), 1);
    final missing = File(p.join(dir.path, 'missing-asset.zip'));
    await missing.writeAsBytes(_zip(entries), flush: true);

    await expectLater(
      _service(dir).inspectPackageFile(missing.path),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('备份缺少附件'),
        ),
      ),
    );
  });

  test('阶段记录写不进去时中止恢复，原数据不动', () async {
    final target = await Directory(p.join(dir.path, 'target')).create();
    final targetPath = p.join(target.path, 'zhixin.db');
    final current = await openZhixinDatabase(path: targetPath);
    addTearDown(current.close);
    await insertRow(current, 'material', {
      'id': 'mat-before',
      'title': '恢复前的材料',
      'source_kind': 'pdf',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    final inspection = await _service(dir)
        .inspectPackageFile((await _exportPackage(dir)).path);
    addTearDown(inspection.dispose);

    // 用同名目录占住第一条阶段记录的发布路径，写入时重命名会失败；阶段记录
    // 与回滚副本都落在 filesDir 下，与正式库文件所在目录无关。
    await Directory(
      p.join(dir.path, '.restore-journal.00000000000000000001.json'),
    ).create();

    await expectLater(
      _service(dir, dbPath: targetPath).restorePackage(
        inspection,
        currentDb: current,
        openDb: () => openZhixinDatabase(path: targetPath),
      ),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          '恢复无法记录阶段，已中止。',
        ),
      ),
    );
    expect((await selectRows(current, 'material')).map((row) => row['id']), [
      'mat-before',
    ], reason: '还没有进入替换阶段，当前库没有被改过');
    expect(File('$targetPath.incoming').existsSync(), isFalse);
  });

  test('快照之前的步骤失败时按原数据未改动画结束', () async {
    final target = await Directory(p.join(dir.path, 'target-fail')).create();
    final targetPath = p.join(target.path, 'zhixin.db');
    final current = await openZhixinDatabase(path: targetPath);
    await insertRow(current, 'material', {
      'id': 'mat-before',
      'title': '恢复前的材料',
      'source_kind': 'pdf',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    final inspection = await _service(dir)
        .inspectPackageFile((await _exportPackage(dir)).path);
    // 关掉的连接在写快照之前做 wal_checkpoint 时失败，走“原数据未改动”这一支。
    await current.close();

    await expectLater(
      _service(dir, dbPath: targetPath).restorePackage(
        inspection,
        currentDb: current,
        openDb: () => openZhixinDatabase(path: targetPath),
      ),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          '恢复失败，原数据未改动。',
        ),
      ),
    );
    expect(File('$targetPath.incoming').existsSync(), isFalse);
    final reopened = await openZhixinDatabase(path: targetPath);
    addTearDown(reopened.close);
    expect((await selectRows(reopened, 'material')).map((row) => row['id']), [
      'mat-before',
    ]);
    expect(
      Directory(dir.path)
          .listSync()
          .where((entity) => p.basename(entity.path).startsWith('.restore')),
      isEmpty,
      reason: '失败后不留下阶段记录与回滚副本',
    );
  });

  Future<RestoreInspection> tamperedInspection(RestoreInspection source) async {
    // 预检之后把暂存库里的材料清空，模拟包里库在复制途中被截断；长度与哈希
    // 按改坏之后重算，让恢复卡在行数核对而不是暂存文件核对。
    final db = sqlite3.open(source.databasePath);
    try {
      db.execute('DELETE FROM material');
    } finally {
      db.close();
    }
    final bytes = await File(source.databasePath).readAsBytes();
    return RestoreInspection(
      schemaVersion: source.schemaVersion,
      appVersion: source.appVersion,
      exportedAt: source.exportedAt,
      stagingDirectory: source.stagingDirectory,
      databasePath: source.databasePath,
      databaseByteLength: bytes.length,
      databaseSha256: sha256.convert(bytes).toString(),
      assets: source.assets,
      expectedRows: source.expectedRows,
      referenceReport: source.referenceReport,
      manifestReferenceReport: source.manifestReferenceReport,
    );
  }

  test('恢复后表行数少于包内记录时退回原来的数据', () async {
    final target = await Directory(p.join(dir.path, 'target-rows')).create();
    final targetPath = p.join(target.path, 'zhixin.db');
    final current = await openZhixinDatabase(path: targetPath);
    addTearDown(current.close);
    await insertRow(current, 'material', {
      'id': 'mat-before',
      'title': '恢复前的材料',
      'source_kind': 'pdf',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    final inspection = await _service(dir)
        .inspectPackageFile((await _exportPackage(dir)).path);
    final broken = await tamperedInspection(inspection);
    expect(broken.expectedRows['material'], 1);

    await expectLater(
      _service(dir, dbPath: targetPath).restorePackage(
        broken,
        currentDb: current,
        openDb: () => openZhixinDatabase(path: targetPath),
      ),
      throwsA(
        isA<BackupException>()
            .having((error) => error.message, 'message', '恢复失败，已退回原来的数据。')
            .having(
              (error) => error.detail,
              'detail',
              contains('恢复后的数据不完整（material 少了记录）'),
            ),
      ),
    );
    final reopened = await openZhixinDatabase(path: targetPath);
    addTearDown(reopened.close);
    expect((await selectRows(reopened, 'material')).map((row) => row['id']), [
      'mat-before',
    ]);
  });

  test('回滚后库打不开时说明回滚没有完成', () async {
    final target = await Directory(p.join(dir.path, 'target-rollback'))
        .create();
    final targetPath = p.join(target.path, 'zhixin.db');
    final current = await openZhixinDatabase(path: targetPath);
    await insertRow(current, 'material', {
      'id': 'mat-before',
      'title': '恢复前的材料',
      'source_kind': 'pdf',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    final inspection = await _service(dir)
        .inspectPackageFile((await _exportPackage(dir)).path);
    final broken = await tamperedInspection(inspection);

    var opened = 0;
    await expectLater(
      _service(dir, dbPath: targetPath).restorePackage(
        broken,
        currentDb: current,
        openDb: () async {
          opened++;
          // 第一次是替换之后重新打开；回滚完成后的那次打开失败。
          if (opened > 1) throw StateError('回滚后的库打不开');
          return openZhixinDatabase(path: targetPath);
        },
      ),
      throwsA(
        isA<BackupException>()
            .having((error) => error.message, 'message', contains('回滚也没有完成'))
            .having((error) => error.detail, 'detail', contains('回滚后的库打不开')),
      ),
    );
    expect(opened, 2);
    // 回滚副本按设计保留，供下次启动继续处理。
    expect(
      Directory(dir.path)
          .listSync()
          .where((entity) => p.basename(entity.path).startsWith('.restore-')),
      isNotEmpty,
    );
  });

  test('回滚快照被删掉时说明回滚没有完成', () async {
    final target = await Directory(p.join(dir.path, 'target-snapshot'))
        .create();
    final targetPath = p.join(target.path, 'zhixin.db');
    final current = await openZhixinDatabase(path: targetPath);
    await insertRow(current, 'material', {
      'id': 'mat-before',
      'title': '恢复前的材料',
      'source_kind': 'pdf',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    final inspection = await _service(dir)
        .inspectPackageFile((await _exportPackage(dir)).path);
    final broken = await tamperedInspection(inspection);

    var opened = 0;
    await expectLater(
      _service(dir, dbPath: targetPath).restorePackage(
        broken,
        currentDb: current,
        openDb: () async {
          opened++;
          // 替换完成之后、核对行数之前，回滚副本被外部删掉（例如磁盘被清理）。
          for (final entity in Directory(dir.path).listSync()) {
            if (entity is Directory &&
                p.basename(entity.path).startsWith('.restore-')) {
              entity.deleteSync(recursive: true);
            }
          }
          return openZhixinDatabase(path: targetPath);
        },
      ),
      throwsA(
        isA<BackupException>()
            .having((error) => error.message, 'message', contains('回滚也没有完成'))
            .having(
              (error) => error.detail,
              'detail',
              allOf(contains('恢复后的数据不完整'), contains('回滚目录里的库或附件不完整')),
            ),
      ),
    );
    expect(opened, 1);
  });

  test('启动清理删掉没写完的阶段文件与残留回滚目录', () async {
    final filesDir = await dir.createTemp('files_');
    final incoming = File(p.join(filesDir.path, 'zhixin.db.incoming'))
      ..writeAsBytesSync([1, 2, 3]);
    final staleRollback = Directory(p.join(filesDir.path, '.restore-123456'))
      ..createSync();
    final staleJournal = File(
      p.join(filesDir.path, '.restore-journal.tmp-00000000000000000001'),
    )..writeAsStringSync('{}');

    final service = DataPackageService(
      filesDir: filesDir.path,
      dbPath: p.join(filesDir.path, 'zhixin.db'),
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    expect(await service.recoverInterruptedRestore(), isFalse);
    expect(incoming.existsSync(), isFalse);
    expect(staleRollback.existsSync(), isFalse);
    expect(staleJournal.existsSync(), isFalse);
  });
}

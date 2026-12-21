import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

/// B23：导出前跑一次 B11 同款引用检查并写进清单；恢复预检对包内库重查一次，
/// 两处结果只进恢复报告，外键缺失与 `link` 悬空都不再拒绝整包。
Future<Directory> _tempDir(String prefix) =>
    Directory.systemTemp.createTemp(prefix);

/// 造一份带悬空引用的库：一条外键缺失的作答，一条 source 端不存在的关联。
Future<String> _seedDb(Directory dir) async {
  final path = p.join(dir.path, 'zhixin.db');
  final db = await openZhixinDatabase(path: path);
  try {
    await insertRow(db, 'material', {
      'id': 'mat-1',
      'title': '概率论讲义',
      'source_kind': 'pdf',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    // 拉取时外键检查是关着的，本机本来就可能留下悬空引用：造数据时也关掉检查。
    await db.withoutForeignKeys(() async {
      await insertRow(db, 'attempt', {
        'id': 'attempt-dangling',
        'question_id': 'question-missing',
        'created_at': '2026-12-20 09:00:00',
        'updated_at': '2026-12-20 09:00:00',
      });
    });
    await insertRow(db, 'link', {
      'id': 'link-dangling',
      'kind': 'about',
      'source_table': 'question',
      'source_id': 'question-missing',
      'target_table': 'material',
      'target_id': 'mat-1',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await db.close();
  }
  return path;
}

DataPackageService _service(Directory dir, {required String dbPath}) =>
    DataPackageService(
      filesDir: dir.path,
      dbPath: dbPath,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );

/// 取出导出包里的清单与各条目，便于改写清单后重新打包。
({Map<String, Object?> manifest, Map<String, List<int>> entries}) _unpack(
  List<int> bytes,
) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final entries = <String, List<int>>{};
  for (final file in archive.files) {
    entries[file.name] = file.content;
  }
  final manifest = jsonDecode(
    utf8.decode(entries[manifestEntryName]!),
  ) as Map<String, Object?>;
  return (manifest: manifest, entries: entries);
}

Uint8List _pack(
  ({Map<String, Object?> manifest, Map<String, List<int>> entries}) unpacked,
) {
  final entries = {
    ...unpacked.entries,
    manifestEntryName: utf8.encode(jsonEncode(unpacked.manifest)),
  };
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.addFile(ArchiveFile.bytes(entry.key, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

void main() {
  test('导出前的引用检查写进清单，恢复照常进行并保留悬空行', () async {
    final source = await _tempDir('zhixin_ref_src_');
    final target = await _tempDir('zhixin_ref_dst_');
    addTearDown(() async {
      for (final dir in [source, target]) {
        try {
          if (await dir.exists()) await dir.delete(recursive: true);
        } on FileSystemException {
          // Windows 上句柄稍后释放，清理报错不影响断言。
        }
      }
    });
    final sourcePath = await _seedDb(source);
    final bytes = await _service(source, dbPath: sourcePath).exportPackage();

    final unpacked = _unpack(bytes);
    final report = unpacked.manifest['reference_report'];
    expect(report, isA<Map<String, Object?>>());
    final reportMap = report! as Map<String, Object?>;
    expect(reportMap['total'], 2, reason: '一条外键缺失与一条 link 悬空');
    expect(reportMap['truncated'], isFalse);

    final inspection = await _service(
      source,
      dbPath: sourcePath,
    ).inspectPackage(bytes);
    addTearDown(inspection.dispose);
    expect(inspection.manifestReferenceReport.count, 2);
    expect(inspection.referenceReport.count, 2);
    expect(inspection.referenceReport.summary, contains('外键 1 处'));
    expect(inspection.referenceReport.summary, contains('关联 1 处'));
    expect(
      inspection.referenceReport.issues.map((issue) => issue.table),
      containsAll(['attempt', 'link']),
    );

    // 恢复入口不再因为外键或关联问题拒绝整包。
    final targetPath = p.join(target.path, 'zhixin.db');
    final current = await openZhixinDatabase(path: targetPath);
    addTearDown(current.close);
    final restored = await _service(target, dbPath: targetPath).restorePackage(
      inspection,
      currentDb: current,
      openDb: () => openZhixinDatabase(path: targetPath),
    );
    addTearDown(restored.close);
    final attempts = await selectRows(restored, 'attempt');
    expect(attempts.map((row) => row['id']), ['attempt-dangling']);
    expect(
      (await selectRows(restored, 'link')).map((row) => row['id']),
      contains('link-dangling'),
    );
  });

  test('旧包缺少 reference_report 时按空报告读取，包内仍会重查', () async {
    final source = await _tempDir('zhixin_ref_old_src_');
    addTearDown(() async {
      try {
        if (await source.exists()) await source.delete(recursive: true);
      } on FileSystemException {
        // 同上。
      }
    });
    final sourcePath = await _seedDb(source);
    final bytes = await _service(source, dbPath: sourcePath).exportPackage();
    final unpacked = _unpack(bytes)..manifest.remove('reference_report');
    final legacy = _pack(unpacked);

    final inspection = await _service(
      source,
      dbPath: sourcePath,
    ).inspectPackage(legacy);
    addTearDown(inspection.dispose);
    expect(inspection.manifestReferenceReport.isEmpty, isTrue);
    expect(inspection.referenceReport.count, 2, reason: '旧包没有导出报告时，包内重查仍然给出结果');
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/backup_manifest.dart' show BackupManifest;
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/domain/models/backup_error.dart';
import 'package:zhixin/domain/rules/attachments.dart';
import 'package:zhixin/domain/rules/package_budget.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

/// 导出改走文件流之后，落盘结果、附件校验与预算拒绝都要按包本身核对：
/// S2 第 5 节要求保持解压预算、哈希验证与临时文件清理，这几条在这里固定。
void main() {
  late Directory dir;
  late String dbPath;
  late RawDatabase db;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_export_to_');
    dbPath = p.join(dir.path, 'zhixin.db');
    db = await openZhixinDatabase(path: dbPath);
  });

  tearDown(() async {
    try {
      await db.close();
    } catch (_) {
      // 用例中途关过库时不再重复关闭。
    }
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上句柄稍后释放，清理报错不影响断言。
    }
  });

  DataPackageService service({PackageBudget budget = const PackageBudget()}) =>
      DataPackageService(
        filesDir: dir.path,
        dbPath: dbPath,
        appVersion: 'test',
        schemaVersion: zhixinSchemaVersion,
        budget: budget,
      );

  Future<String> seedAsset(Uint8List bytes) async {
    final hash = AssetStore.hashBytes(bytes);
    final questions = QuestionRepository(db);
    final id = await questions.create(stem: '导出前的题目', imageHashes: [hash]);
    await AttemptRepository(db).ensureOpen(id);
    await AssetStore(filesDir: dir.path).putBytes(db, hash, bytes);
    return hash;
  }

  test('数据包清单必须显式标明当前格式版本', () {
    final manifest = const BackupManifest(
      schemaVersion: zhixinSchemaVersion,
      appVersion: 'test',
      exportedAt: '2026-12-21T00:00:00Z',
      assetCount: 0,
      assets: {},
    ).toJson();
    expect(manifest['format_version'], BackupManifest.currentFormatVersion);
    expect(BackupManifest.fromJson(manifest).toJson(), manifest);
    expect(
      () => BackupManifest.fromJson({...manifest}..remove('format_version')),
      throwsFormatException,
    );
    for (final invalid in [null, 0, -1, '1', 1.0, true]) {
      expect(
        () => BackupManifest.fromJson({...manifest, 'format_version': invalid}),
        throwsFormatException,
      );
    }
  });

  test('清单必须含有引用报告对象', () {
    final full = BackupManifest(
      schemaVersion: 43,
      appVersion: 'test',
      exportedAt: '2026-12-21T00:00:00Z',
      assetCount: 0,
      assets: const {},
    ).toJson();
    expect((full['reference_report'] as Map)['issues'], isEmpty);
    expect((full['reference_report'] as Map)['total'], 0);

    for (final invalid in [null, 'oops', 3, true, <Object?>[]]) {
      expect(
        () => BackupManifest.fromJson({...full, 'reference_report': invalid}),
        throwsFormatException,
      );
    }

    final noted = BackupManifest.fromJson({
      ...full,
      'reference_report': {
        'issues': [
          {
            'kind': 'foreign_key',
            'table': 'message',
            'id': 'msg-1',
            'detail': '外键引用的记录不存在',
          },
        ],
        'total': 1,
        'truncated': false,
      },
    });
    expect(noted.referenceReport.count, 1);
    expect(
      noted.referenceReport.issues.single.describe,
      contains('外键：message/msg-1'),
    );
  });

  test('新版容器即使没有整库字段也提示更新应用', () {
    expect(
      () => BackupManifest.fromJson({'format_version': 2}),
      throwsA(
        isA<BackupException>().having(
          (e) => e.message,
          'message',
          contains('更新应用'),
        ),
      ),
    );
  });

  test('只从导出副本清除同步状态和写入时间，保留普通设置', () async {
    for (final key in ['sync_conflicts', 'hlc_future', 'syncing', 'hlcX']) {
      await db.execute(
        "INSERT INTO app_meta (key,value,updated_at) VALUES (?,'1','2026-12-21T00:00:00.000Z')",
        [key],
      );
    }
    const query = 'SELECT key, value FROM app_meta ORDER BY key';
    final original = await db.rawQuery(query);
    // 恢复预检会初始化本机协议版本，直接检查压缩包里的原始副本。
    final archive = ZipDecoder().decodeBytes(await service().exportPackage());
    final copy = File(p.join(dir.path, 'snapshot.db'));
    await copy.writeAsBytes(archive.findFile(dbEntryName)!.content);
    final snapshot = openReadOnlyDatabase(copy.path);
    addTearDown(snapshot.close);
    expect(
      await snapshot.rawQuery(query),
      original.where((row) {
        final key = row['key'] as String;
        return !key.startsWith('sync_') && !key.startsWith('hlc_');
      }).toList(),
    );
    expect(await db.rawQuery(query), original);
  });

  test('重复内容压缩比过高时仍能导出并通过原有预检，预算不足时保留旧包', () async {
    final bytes = Uint8List(2 * 1024 * 1024);
    final hash = await seedAsset(bytes);
    final target = File(p.join(dir.path, 'saved.zhixin.zip'));
    await service().exportPackageTo(target.path);
    final inspection = await service().inspectPackageFile(target.path);
    addTearDown(inspection.dispose);
    final asset = inspection.assets[assetZipPath(hash)]!;
    expect(
      AssetStore.hashBytes(await File(asset.stagedPath).readAsBytes()),
      hash,
    );

    final saved = AssetStore.hashBytes(await target.readAsBytes());
    await expectLater(
      service(budget: const PackageBudget(maxPackageBytes: 1024 * 1024))
          .exportPackageTo(target.path),
      throwsA(isA<BackupException>()),
    );
    expect(AssetStore.hashBytes(await target.readAsBytes()), saved);
  });

  test('按路径导出只留下最终包，预检读回同一份附件与整库', () async {
    final hash = await seedAsset(Uint8List.fromList([1, 2, 3, 4, 5]));
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    final out = Directory(p.join(dir.path, 'out'));
    await out.create();
    final target = File(p.join(out.path, 'package.zip'));

    await service().exportPackageTo(target.path);

    expect(await target.exists(), isTrue);
    expect(await File('${target.path}.partial').exists(), isFalse);
    expect(await out.list().map((entity) => p.basename(entity.path)).toList(), [
      'package.zip',
    ], reason: '写完只留最终包，半成品与临时目录都不留在导出目录');

    final inspection = await service().inspectPackage(
      await target.readAsBytes(),
    );
    addTearDown(inspection.dispose);
    expect(inspection.assets, hasLength(1));
    expect(inspection.assets.keys.single, assetZipPath(hash));
    expect(inspection.databaseByteLength, greaterThan(0));
    expect(inspection.rowCount, greaterThan(0));
    final stagedAsset = File(inspection.assets.values.single.stagedPath);
    expect(
      await stagedAsset.readAsBytes(),
      Uint8List.fromList([1, 2, 3, 4, 5]),
    );
    expect(await File(inspection.databasePath).exists(), isTrue);
  });

  test('覆盖导出只替换通过检查的包，保留同名的其他临时文件', () async {
    final out = await dir.createTemp('out');
    final target = File(p.join(out.path, 'package.zip'));
    final other = File('${target.path}.partial');
    await target.writeAsString('previous');
    await other.writeAsString('in progress');

    await expectLater(
      service(budget: const PackageBudget(maxPackageBytes: 1))
          .exportPackageTo(target.path),
      throwsA(isA<BackupException>()),
    );
    expect(await target.readAsString(), 'previous');
    expect(await other.readAsString(), 'in progress');
    expect(await out.list().length, 2);

    await service().exportPackageTo(target.path);
    final inspection = await service().inspectPackageFile(target.path);
    addTearDown(inspection.dispose);
    expect(await other.readAsString(), 'in progress');
    expect(await out.list().length, 2);
  });

  test('附件内容与哈希不符时拒绝导出，不留下半成品', () async {
    final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);
    final hash = await seedAsset(bytes);
    // 直接改掉磁盘上的文件，模拟只坏了内容的附件。
    final onDisk = File(
      p.join(dir.path, assetsDirName, assetRelativePath(hash)),
    );
    await onDisk.writeAsBytes(Uint8List.fromList([9, 9, 9]), flush: true);
    final out = Directory(p.join(dir.path, 'out'));
    await out.create();
    final target = File(p.join(out.path, 'package.zip'));

    await expectLater(
      service().exportPackageTo(target.path),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('附件校验失败'),
        ),
      ),
    );
    expect(await target.exists(), isFalse);
    expect(await File('${target.path}.partial').exists(), isFalse);
  });

  test('超过单附件上限时按小预算拒绝，当前库与目标目录都不动', () async {
    await seedAsset(Uint8List.fromList([1, 2, 3, 4, 5]));
    final out = Directory(p.join(dir.path, 'out'));
    await out.create();
    final target = File(p.join(out.path, 'package.zip'));

    await expectLater(
      service(budget: const PackageBudget(maxAttachmentBytes: 2))
          .exportPackageTo(target.path),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('附件缺失或超过大小限制'),
        ),
      ),
    );
    expect(await out.list().isEmpty, isTrue);
  });
}

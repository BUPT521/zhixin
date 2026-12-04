import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../domain/rules/attachments.dart';
import '../../domain/rules/package_budget.dart';
import '../../domain/rules/time_policy.dart';
import '../atomic_file.dart';
import '../backup/backup_manifest.dart';
import '../../domain/models/restore_inspection.dart';
import '../backup/restore_validation.dart';
import 'asset_store.dart';
import 'revision_engine.dart';
import '../db/raw_executor.dart';
import '../../domain/models/revision_models.dart';

/// 当前数据包与版本库备份。
///
/// 当前数据包只包含干净的业务投影与仍被引用的附件，导入时通过同一个数据入口
/// 追加一条提交；版本库备份是 `VACUUM INTO` 生成的整库快照，包含 `HEAD`、
/// 保留历史、命名版本与附件，交回现有恢复流程替换连接。两类数据包都不含
/// 诊断记录与密钥。
class RevisionPackageService {
  RevisionPackageService({
    required this.engine,
    required this.assets,
    required this.schemaVersion,
    required this.appVersion,
    this.budget = const PackageBudget(),
    this.clock = systemClock,
  });

  final RevisionEngine engine;
  final AssetStore assets;
  final int schemaVersion;
  final String appVersion;

  /// 解压预算；当前数据包在读取 manifest、data 与附件之前执行，
  /// 版本库备份在确认 kind 与 schema 之后、读取 `zhixin.db` 之前执行。
  final PackageBudget budget;
  final Clock clock;

  static const String _manifestEntry = 'manifest.json';
  static const String _dataEntry = 'data.json';
  static const String _assetPrefix = 'assets/';
  static const String _databaseEntry = 'zhixin.db';

  /// 导出当前的业务投影与附件。
  ///
  /// 包内清单按数据库引用生成；有附件读不出或哈希不符时中止导出并列出缺项，
  /// 不生成一个看起来完整的包。否则用户要等到换机恢复时才会发现图片缺失。
  Future<void> exportCurrent(RawDatabase db, String outputPath) async {
    final exportedAtIso = clock().toUtc().toIso8601String();
    final worker = isolateWorkerOf(db);
    if (worker != null) {
      return worker.exportCurrent(
        outputPath: outputPath,
        schemaVersion: schemaVersion,
        appVersion: appVersion,
        exportedAtIso: exportedAtIso,
      );
    }
    return exportCurrentInProcess(
      db,
      engine: engine,
      assets: assets,
      outputPath: outputPath,
      schemaVersion: schemaVersion,
      appVersion: appVersion,
      exportedAtIso: exportedAtIso,
    );
  }

  /// 在当前 isolate 内读取投影、核对附件并写出当前数据包；供内存库测试与后台
  /// 数据库 isolate 的导出入口共用。
  static Future<void> exportCurrentInProcess(
    RawDatabase db, {
    required RevisionEngine engine,
    required AssetStore assets,
    required String outputPath,
    required int schemaVersion,
    required String appVersion,
    required String exportedAtIso,
  }) async {
    final projection = await engine.readProjection(db);
    final projectionJson = encodeProjection(projection);
    final hashes = AssetStore.hashesInProjection(projection).toList()..sort();
    final missing = <String>[];
    for (final hash in hashes) {
      if (!await assets.verify(db, hash)) missing.add(hash);
    }
    if (missing.isNotEmpty) {
      throw BackupException('导出中止：${assetProblem(missing)}');
    }
    final output = File(outputPath);
    await output.parent.create(recursive: true);
    if (await output.exists()) await output.delete();
    final encoder = ZipFileEncoder();
    var opened = false;
    try {
      encoder.create(output.path, level: 6);
      opened = true;
      final manifest = {
        'kind': 'current_data',
        'schema_version': schemaVersion,
        'app_version': appVersion,
        'exported_at': exportedAtIso,
        'projection_sha256': sha256
            .convert(utf8.encode(projectionJson))
            .toString(),
        'asset_count': hashes.length,
        'assets': hashes,
      };
      encoder.addArchiveFile(
        ArchiveFile.bytes(
          _manifestEntry,
          utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest)),
        ),
      );
      encoder.addArchiveFile(
        ArchiveFile.bytes(_dataEntry, utf8.encode(projectionJson)),
      );
      for (final hash in hashes) {
        final bytes = await assets.readBytes(db, hash);
        if (bytes == null) throw BackupException('附件 $hash 无法读取');
        encoder.addArchiveFile(ArchiveFile.bytes('$_assetPrefix$hash', bytes));
      }
      await encoder.close();
      opened = false;
    } catch (error) {
      if (opened) {
        try {
          await encoder.close();
        } catch (_) {
          // 保留原始错误。
        }
      }
      if (await output.exists()) await output.delete();
      rethrow;
    }
  }

  /// 导入当前数据包；目标库必须仍是预览时的 `HEAD`。
  ///
  /// 解包、校验、JSON 解码与附件哈希核对在短任务 isolate 内执行，不占界面线程。
  Future<RevisionCommit> importCurrent(
    RawDatabase db,
    Uint8List bytes, {
    required int expectedHead,
  }) async {
    final currentSchema = schemaVersion;
    final currentBudget = budget;
    final decoded = await Isolate.run(
      () => _decodeCurrentPackageInIsolate(
        bytes: bytes,
        schemaVersion: currentSchema,
        budget: currentBudget,
      ),
    );
    return engine.importProjection(
      db,
      decoded.projection,
      expectedHead: expectedHead,
      attachments: decoded.attachments,
    );
  }

  static ({Projection projection, Map<String, Uint8List> attachments})
  _decodeCurrentPackageInIsolate({
    required Uint8List bytes,
    required int schemaVersion,
    required PackageBudget budget,
  }) {
    final archive = ZipDecoder().decodeBytes(bytes);
    _checkBudgetFor(archive, bytes.length, budget);
    final manifestFile = archive.findFile(_manifestEntry);
    final dataFile = archive.findFile(_dataEntry);
    if (manifestFile == null || dataFile == null) {
      throw const FormatException('当前数据包缺少 manifest.json 或 data.json');
    }
    final manifest = jsonDecode(utf8.decode(manifestFile.content as List<int>));
    if (manifest is! Map || manifest['kind'] != 'current_data') {
      throw const FormatException('不是当前数据包');
    }
    final version = manifest['schema_version'];
    if (version != schemaVersion) {
      throw FormatException('数据包是 schema v$version，当前只接受 v$schemaVersion');
    }
    final projectionJson = utf8.decode(dataFile.content as List<int>);
    final checksum = manifest['projection_sha256'];
    if (checksum != sha256.convert(utf8.encode(projectionJson)).toString()) {
      throw const FormatException('当前数据包校验值不一致');
    }
    final projection = decodeProjection(projectionJson);
    final required = AssetStore.hashesInProjection(projection).toList()..sort();
    final declared = manifest['assets'];
    final declaredHashes = declared is List
        ? (declared.whereType<String>().toList()..sort())
        : const <String>[];
    if (declaredHashes.join(',') != required.join(',')) {
      throw const FormatException('当前数据包附件清单不一致');
    }
    final attachmentBytes = <String, Uint8List>{};
    for (final hash in required) {
      final file = archive.findFile('$_assetPrefix$hash');
      final content = file?.content;
      if (content == null) throw FormatException('缺少附件 $hash');
      final data = Uint8List.fromList(content as List<int>);
      if (AssetStore.hashBytes(data) != hash) {
        throw FormatException('附件 $hash 校验失败');
      }
      attachmentBytes[hash] = data;
    }
    return (projection: projection, attachments: attachmentBytes);
  }

  /// 版本库备份：`VACUUM INTO` 生成一致的暂存库，后续只读校验、附件核对与
  /// 打包在短任务 isolate 内完成，不占界面线程。
  Future<void> backupRepository(RawDatabase db, String outputPath) async {
    final output = File(outputPath);
    await output.parent.create(recursive: true);
    final temporaryDb = File('${output.path}${AtomicFile.temporarySuffix}.db');
    if (await temporaryDb.exists()) await temporaryDb.delete();
    final exportedAtIso = clock().toUtc().toIso8601String();
    final currentSchema = schemaVersion;
    final currentAppVersion = appVersion;
    final assetsRoot = (await assets.directoryFor(db)).path;
    try {
      await db.execute('VACUUM INTO ?', [temporaryDb.path]);
      await Isolate.run(
        () => _finalizeRepositoryBackup(
          temporaryDbPath: temporaryDb.path,
          assetsRoot: assetsRoot,
          outputPath: output.path,
          schemaVersion: currentSchema,
          appVersion: currentAppVersion,
          exportedAtIso: exportedAtIso,
        ),
      );
    } finally {
      if (await temporaryDb.exists()) await temporaryDb.delete();
    }
  }

  /// 预检版本库备份：校验通过后返回包内规模、导出信息与可以恢复的字节。
  ///
  /// 不是版本库备份时返回 null；声明为版本库但校验失败时抛出 [FormatException]。
  /// 恢复入口先调用它，向用户说明包内规模，再决定是否覆盖当前库。结果与当前
  /// 数据包共用 [RestoreInspection]，`schemaVersion` 取 manifest 里已经核对过的值。
  /// 解压、只读校验与历史重放全部在短任务 isolate 内执行。
  Future<RestoreInspection?> inspectRepository(Uint8List bytes) {
    final currentSchema = schemaVersion;
    final currentBudget = budget;
    return Isolate.run(
      () => _inspectRepositoryInIsolate(
        bytes: bytes,
        schemaVersion: currentSchema,
        budget: currentBudget,
      ),
    );
  }

  static Future<void> _finalizeRepositoryBackup({
    required String temporaryDbPath,
    required String assetsRoot,
    required String outputPath,
    required int schemaVersion,
    required String appVersion,
    required String exportedAtIso,
  }) async {
    final temporaryDb = File(temporaryDbPath);
    final output = File(outputPath);
    final assetStore = AssetStore(assetsDir: assetsRoot);
    final engine = RevisionEngine(assets: assetStore);
    RawDatabase? copy;
    try {
      copy = openReadOnlyDatabase(temporaryDbPath);
      final stagedProblem = await _stagedProblemFor(
        temporaryDbPath,
        schemaVersion,
      );
      if (stagedProblem != null) throw BackupException('备份中止：$stagedProblem');
      final head = await engine.headId(copy);
      final assetsProblem = assetProblem(await engine.verifyAssets(copy));
      if (assetsProblem != null) {
        throw BackupException('备份中止：$assetsProblem');
      }
      final hashes = (await engine.allReferencedAssetHashes(copy)).toList()
        ..sort();
      final assetManifest = <String, String>{};
      final assetEntries = <({String zipPath, Uint8List bytes})>[];
      for (final hash in hashes) {
        final bytes = await assetStore.readBytes(copy, hash);
        if (bytes == null || AssetStore.hashBytes(bytes) != hash) {
          throw BackupException('备份中止：附件 $hash 缺失或校验失败');
        }
        final entryPath = assetZipPath(hash, sharded: true);
        assetManifest[entryPath] = hash;
        assetEntries.add((zipPath: entryPath, bytes: bytes));
      }
      final digest = sha256.convert(await temporaryDb.readAsBytes()).toString();
      final manifest = BackupManifest(
        schemaVersion: schemaVersion,
        appVersion: appVersion,
        exportedAt: exportedAtIso,
        imageCount: 0,
        images: const {},
      );
      final encoder = ZipFileEncoder();
      var opened = false;
      try {
        if (await output.exists()) await output.delete();
        encoder.create(output.path, level: 6);
        opened = true;
        encoder.addArchiveFile(
          ArchiveFile.bytes(
            _manifestEntry,
            utf8.encode(
              const JsonEncoder.withIndent('  ').convert({
                ...manifest.toJson(),
                'kind': 'repository',
                'head': head,
                'database_sha256': digest,
                'asset_count': assetEntries.length,
                'assets': assetManifest,
              }),
            ),
          ),
        );
        await encoder.addFile(temporaryDb, _databaseEntry);
        for (final entry in assetEntries) {
          encoder.addArchiveFile(ArchiveFile.bytes(entry.zipPath, entry.bytes));
        }
        await encoder.close();
        opened = false;
      } catch (_) {
        if (opened) {
          try {
            await encoder.close();
          } catch (_) {
            // 保留原始错误。
          }
        }
        if (await output.exists()) await output.delete();
        rethrow;
      }
    } finally {
      await copy?.close();
    }
  }

  static Future<RestoreInspection?> _inspectRepositoryInIsolate({
    required Uint8List bytes,
    required int schemaVersion,
    required PackageBudget budget,
  }) async {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('这个文件不是知新导出的 zip 数据包');
    }
    final manifestFile = archive.findFile(_manifestEntry);
    if (manifestFile == null) return null;
    final manifest = jsonDecode(utf8.decode(manifestFile.content as List<int>));
    if (manifest is! Map || manifest['kind'] != 'repository') return null;
    final version = manifest['schema_version'];
    if (version is! int || version != schemaVersion) {
      throw FormatException('版本库备份是 schema v$version，当前只接受 v$schemaVersion');
    }
    _checkBudgetFor(archive, bytes.length, budget);
    final dbFile = archive.findFile(_databaseEntry);
    if (dbFile == null) throw const FormatException('版本库备份缺少 zhixin.db');
    final data = Uint8List.fromList(dbFile.content as List<int>);
    final digest = manifest['database_sha256'];
    if (digest is String && sha256.convert(data).toString() != digest) {
      throw const FormatException('版本库备份的数据库校验值不一致');
    }

    final assetBytes = <String, Uint8List>{};
    final rawAssets = manifest['assets'];
    if (rawAssets != null) {
      if (rawAssets is! Map) {
        throw const FormatException('版本库备份的附件清单格式不对');
      }
      final declaredCount = manifest['asset_count'];
      if (declaredCount is int && declaredCount != rawAssets.length) {
        throw const FormatException('版本库备份的 asset_count 与清单数量不一致');
      }
      final declaredEntries = <String, String>{};
      for (final item in rawAssets.entries) {
        final key = item.key;
        final hash = item.value;
        if (key is! String ||
            hash is! String ||
            !AssetStore.isHash(hash) ||
            key != assetZipPath(hash, sharded: true)) {
          throw const FormatException('版本库备份的附件清单包含无效条目');
        }
        declaredEntries[key] = hash;
      }
      for (final file in archive.files) {
        if (file.isDirectory || !file.name.startsWith(_assetPrefix)) continue;
        if (!declaredEntries.containsKey(file.name)) {
          throw FormatException('版本库备份包含未登记的附件条目：${file.name}');
        }
      }
      for (final item in declaredEntries.entries) {
        final archiveEntry = archive.findFile(item.key);
        if (archiveEntry == null) {
          throw FormatException('版本库备份缺少附件 ${item.value}');
        }
        final entryBytes = Uint8List.fromList(
          archiveEntry.content as List<int>,
        );
        if (AssetStore.hashBytes(entryBytes) != item.value) {
          throw FormatException('版本库备份附件 ${item.value} 校验失败');
        }
        assetBytes[item.key] = entryBytes;
      }
    }

    final dir = await Directory.systemTemp.createTemp(
      'zhixin_repository_check_',
    );
    final path = p.join(dir.path, 'backup.db');
    final stagedAssetsDir = p.join(dir.path, assetsDirName);
    final engine = RevisionEngine(
      assets: AssetStore(assetsDir: stagedAssetsDir),
    );
    RawDatabase? copy;
    try {
      await File(path).writeAsBytes(data, flush: true);
      for (final entry in assetBytes.entries) {
        final target = File(p.joinAll([dir.path, ...entry.key.split('/')]));
        await target.parent.create(recursive: true);
        await target.writeAsBytes(entry.value, flush: true);
      }
      // 恢复入口不再重跑校验：版本、对象白名单、物理完整性、外键与表结构都在
      // 这里一次做完，恢复只写入已经通过的字节。
      await StagedRestoreValidator(schemaVersion: schemaVersion)
          .validate(path: path, manifestSchemaVersion: version);
      copy = openReadOnlyDatabase(path);
      final head = await engine.headId(copy);
      final declaredHead = manifest['head'];
      if (declaredHead is int && declaredHead != head) {
        throw const FormatException('版本库备份声明的 HEAD 与数据库不一致');
      }
      await engine.projectionAt(copy, head);
      final assetsProblem = assetProblem(await engine.verifyAssets(copy));
      if (assetsProblem != null) {
        throw FormatException('版本库备份校验失败：$assetsProblem');
      }
      final commits = await copy.rawQuery(
        'SELECT COUNT(*) AS count FROM revision_commit',
      );
      final names = await copy.rawQuery(
        'SELECT COUNT(*) AS count FROM revision_ref',
      );
      int countOf(List<Map<String, Object?>> rows) =>
          rows.isEmpty ? 0 : (rows.first['count'] as int? ?? 0);
      final exportedAt = manifest['exported_at'];
      final appVersionOfBackup = manifest['app_version'];
      return RestoreInspection(
        kind: RestorePackageKind.repository,
        schemaVersion: version,
        head: head,
        commitCount: countOf(commits),
        namedCount: countOf(names),
        exportedAt: exportedAt is String ? exportedAt : '',
        appVersion: appVersionOfBackup is String ? appVersionOfBackup : '',
        databaseBytes: data,
        assets: assetBytes,
        expectedRows: await versionedRowCounts(copy),
      );
    } finally {
      await copy?.close();
      // 清理失败不能顶替校验结论：按当前结构打开失败时文件句柄可能还没归还，
      // 临时目录留给系统清理，预检仍然按发现的问题报告。
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {
        // 忽略清理失败。
      }
    }
  }

  static void _checkBudgetFor(
    Archive archive,
    int packageBytes,
    PackageBudget budget,
  ) {
    final problem = budget.problem(
      packageBytes: packageBytes,
      entries: archive.files.map(
        (file) => PackageBudgetEntry(
          name: file.name,
          uncompressedBytes: file.size,
          isDirectory: file.isDirectory,
        ),
      ),
    );
    if (problem != null) throw FormatException(problem);
  }

  static Future<String?> _stagedProblemFor(
    String path,
    int schemaVersion,
  ) async {
    final problem = await StagedDatabaseValidator(schemaVersion: schemaVersion)
        .readOnlyProblem(path, manifestSchemaVersion: schemaVersion);
    if (problem == null) return null;
    return '${problem.category}：${problem.detail}';
  }
}

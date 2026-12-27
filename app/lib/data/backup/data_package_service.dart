import 'dart:io';
import 'dart:convert';

import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../asset_store.dart';

import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../db/app_database.dart';
import '../repository/sync_repository.dart';
import '../../domain/rules/attachments.dart';
import '../../domain/rules/package_budget.dart';
import '../db/raw_executor.dart';
import '../db/sqlite_settings.dart';
import '../../domain/rules/time_policy.dart';
import 'backup_manifest.dart';
import 'reading_copy.dart';
import 'reference_check.dart';
import '../../domain/models/reference_report.dart';
import '../../domain/models/restore_inspection.dart';
import 'restore_journal.dart';
import 'restore_validation.dart';

/// 导出包里的固定文件名。
const String manifestEntryName = 'manifest.json';
const String dbEntryName = 'zhixin.db';
const String imagesEntryDir = questionImagesDirName;
const String assetsEntryDir = assetsDirName;

/// 恢复推进到了哪一步：只有正式库关闭之后才需要回滚。
enum _RestorePhase {
  /// 写阶段记录与回滚快照，正式库还开着；失败时原数据没有被改过。
  snapshotting,

  /// 正式库已经关闭，库与附件可能已经被替换。
  replacing,

  /// 替换完成并重新打开了连接，正在核对。
  reopening,
}

/// 导出与恢复本地库及其仍被引用的图片；格式规则见 01 第 7 章。
///
/// 只碰文件与传入的数据库连接，不依赖 Flutter，测试里用 `openTestDb` 一类入口就能跑。
/// 导出与恢复都只处理当前 schema：恢复入口不接受其他版本的包。
class DataPackageService {
  DataPackageService({
    required this.filesDir,
    required this.dbPath,
    required this.appVersion,
    required this.schemaVersion,
    this.budget = const PackageBudget(),
    this.clock = systemClock,
    Future<Directory> Function()? createStagingDirectory,
  }) : _createStagingDirectory =
           createStagingDirectory ?? _createDefaultStagingDirectory;

  final String filesDir;
  final String dbPath;
  final String appVersion;
  final int schemaVersion;

  /// 解压预算；在读取 manifest、数据库与附件之前执行。
  final PackageBudget budget;
  final Clock clock;

  /// 每次预检创建一个隔离暂存目录；测试可注入一个受控目录来模拟写入失败。
  final Future<Directory> Function() _createStagingDirectory;

  static Future<Directory> _createDefaultStagingDirectory() =>
      Directory.systemTemp.createTemp(restoreStagingPrefix);

  static const _exportPrefix = '.zhixin_export_';
  static const _partialName = 'package.partial';
  static final _exportName = RegExp(
    '^${RegExp.escape(_exportPrefix)}'
    r'[a-zA-Z0-9]+$',
  );
  static final _activeExports = <String>{};
  static final _restoreName = RegExp(
    '^${RegExp.escape(restoreStagingPrefix)}'
    r'(?:bytes_)?[a-zA-Z0-9]+$',
  );

  /// 把当前空间导出的 `.zhixin.zip` 直接写到 [path]。
  ///
  /// 附件与库文件按文件流写入压缩包，压缩包本身也边压边落盘，内存里只留一个
  /// 压缩缓冲区；因此导出 1 GiB 上限的包不再需要先把附件、档案与整包各留
  /// 一份。哈希核对同样按文件流计算。每次导出在目标目录下独立暂存，
  /// 通过预算检查后才改名替换旧包，失败时只清理本次导出的文件。
  /// 本地备份附带离线阅读页，云端备份与同步暂存包只需恢复数据。
  Future<void> exportPackageTo(
    String path, {
    bool includeReadingPage = true,
    Future<String?> Function(Set<String> missing)? fetchMissing,
  }) async {
    // 在调用方登记目录，后台压缩与维护清理才能看到同一份活动清单。
    final staging = await File(path).parent.createTemp(_exportPrefix);
    final key = p.normalize(staging.absolute.path);
    _activeExports.add(key);
    try {
      await _writePackage(
        path,
        staging.path,
        includeReadingPage: includeReadingPage,
        fetchMissing: fetchMissing,
      );
    } finally {
      await _removeExportStage(staging);
      _activeExports.remove(key);
    }
  }

  Future<void> _writePackage(
    String path,
    String stagingPath, {
    required bool includeReadingPage,
    required Future<String?> Function(Set<String>)? fetchMissing,
  }) async {
    final source = dbPath,
        root = filesDir,
        version = appVersion,
        schema = schemaVersion,
        target = path;
    final now = clock().toUtc();
    final stamp = now.toIso8601String();
    final limits = budget;
    final temp = await Directory.systemTemp.createTemp('zhixin_export_');
    try {
      final copy = p.join(temp.path, dbEntryName);
      // 只向调用方请求本次快照缺少的原件，下载期间新增的记录留到下次导出。
      final snapshotAssets = await Isolate.run(() async {
        final db = sqlite.sqlite3.open(source, mode: sqlite.OpenMode.readOnly);
        db.execute('PRAGMA busy_timeout = $zhixinSqliteBusyTimeoutMillis');
        try {
          db.execute('VACUUM INTO ?', [copy]);
        } finally {
          db.close();
        }
        final snapshot = sqlite.sqlite3.open(copy);
        snapshot.execute(
          'PRAGMA busy_timeout = $zhixinSqliteBusyTimeoutMillis',
        );
        try {
          if (snapshot.userVersion != schema) {
            throw const BackupException('数据库版本不匹配');
          }
          snapshot.execute('PRAGMA secure_delete = ON');
          snapshot.execute('DELETE FROM sync_outbox');
          snapshot.execute('DELETE FROM action_receipt');
          snapshot.execute(
            "DELETE FROM app_meta WHERE key GLOB 'sync_*' OR key GLOB 'hlc_*'",
          );
          snapshot.execute('VACUUM');
        } finally {
          snapshot.close();
        }
        final read = openReadOnlyDatabase(copy);
        try {
          // 回收站保留期内的原件也属于备份。
          final hashes = await AssetStore.retainedHashes(read, now: now);
          final missing = <String>{};
          for (final hash in hashes) {
            if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
              throw const BackupException('附件哈希格式不正确');
            }
            if (!File(p.join(root, assetsEntryDir, assetRelativePath(hash)))
                .existsSync()) {
              missing.add(hash);
            }
          }
          return (
            hashes: hashes,
            missing: missing,
            report: await checkReferences(read),
          );
        } finally {
          await read.close();
        }
      });
      final missing = snapshotAssets.missing;
      final hint = missing.isEmpty ? null : await fetchMissing?.call(missing);
      await Isolate.run(() async {
        final verified = <String, ({File file, int size})>{};
        var remaining = 0;
        for (final hash in snapshotAssets.hashes) {
          final file = File(
            p.join(root, assetsEntryDir, assetRelativePath(hash)),
          );
          if (!await file.exists()) {
            remaining++;
            continue;
          }
          final size = await file.length();
          if (size > limits.maxAttachmentBytes) {
            throw const BackupException('单个附件超过大小限制，未生成备份');
          }
          if (await _sha256OfFile(file) != hash) {
            throw const BackupException('附件校验失败');
          }
          verified[hash] = (file: file, size: size);
        }
        if (remaining > 0) {
          throw BackupException(
            '本机缺少 $remaining 个附件，未生成备份。${hint ?? '请在“传输管理”中补齐后再导出'}',
          );
        }
        final page = includeReadingPage
            ? File(p.join(temp.path, readingPageEntryName))
            : null;
        final paths = page == null
            ? const <String, String>{}
            : writeReadingPage(
                snapshotPath: copy,
                destination: page,
                assets: verified,
                budget: limits,
                now: now,
              );
        // 回收站等不在网页展示的附件仍按原哈希路径保存。
        final digests = {
          for (final hash in verified.keys)
            paths[hash] ?? assetZipPath(hash): hash,
        };
        final manifest = BackupManifest(
          schemaVersion: schema,
          appVersion: version,
          exportedAt: stamp,
          assetCount: digests.length,
          assets: digests,
          referenceReport: snapshotAssets.report,
        );
        final manifestBytes = utf8.encode(jsonEncode(manifest.toJson()));
        final partial = File(p.join(stagingPath, _partialName));
        Future<int> encode({int? level}) async {
          final encoder = ZipFileEncoder();
          encoder.create(partial.path, level: level);
          try {
            encoder.addArchiveFile(
              ArchiveFile.bytes(manifestEntryName, manifestBytes),
            );
            encoder.addFileSync(File(copy), dbEntryName);
            if (page != null) encoder.addFileSync(page, readingPageEntryName);
            for (final asset in digests.entries) {
              encoder.addFileSync(verified[asset.value]!.file, asset.key);
            }
          } finally {
            await encoder.close();
          }
          return partial.length();
        }

        // 预算按实际写出的字节与已知条目大小核对：导出就不再解码一遍整包，
        // 解压在恢复入口做一次即可。
        final entries = [
          PackageBudgetEntry(
            name: manifestEntryName,
            uncompressedBytes: manifestBytes.length,
            isDirectory: false,
          ),
          PackageBudgetEntry(
            name: dbEntryName,
            uncompressedBytes: await File(copy).length(),
            isDirectory: false,
          ),
          if (page != null)
            PackageBudgetEntry(
              name: readingPageEntryName,
              uncompressedBytes: await page.length(),
              isDirectory: false,
            ),
          for (final asset in digests.entries)
            PackageBudgetEntry(
              name: asset.key,
              uncompressedBytes: verified[asset.value]!.size,
              isDirectory: false,
            ),
        ];
        var size = await encode();
        final rawSize = entries.fold<int>(
          0,
          (sum, item) => sum + item.uncompressedBytes,
        );
        // 重复内容可能让本机生成的包超过恢复压缩比。仅在原样存储也符合预算时
        // 用同一份快照重写暂存包，再按含 ZIP 头的实际大小执行完整预检。
        if (rawSize > size * limits.maxCompressionRatio &&
            limits.problem(packageBytes: rawSize, entries: entries) == null) {
          size = await encode(level: ZipFileEncoder.store);
        }
        final problem = limits.problem(packageBytes: size, entries: entries);
        if (problem != null) throw BackupException(problem);
        await partial.rename(target);
      });
    } finally {
      await _deleteQuietly(temp);
    }
  }

  /// 按字节导出供预检与界面用例使用，生产导出走 [exportPackageTo]。
  Future<Uint8List> exportPackage({
    Future<String?> Function(Set<String> missing)? fetchMissing,
  }) async {
    final temp = await Directory.systemTemp.createTemp('zhixin_export_bytes_');
    final target = File(p.join(temp.path, 'package.zip'));
    try {
      await exportPackageTo(target.path, fetchMissing: fetchMissing);
      return await target.readAsBytes();
    } finally {
      await _deleteQuietly(temp);
    }
  }

  /// 按字节预检时先写入临时文件，再调用 [inspectPackageFile]。
  ///
  /// 生产恢复与基准都走文件路径入口，不再为了预检把包留在内存里。
  Future<RestoreInspection> inspectPackage(Uint8List bytes) async {
    final temp = await Directory.systemTemp.createTemp(
      '${restoreStagingPrefix}bytes_',
    );
    try {
      final source = File(p.join(temp.path, 'package.zip'));
      await source.writeAsBytes(bytes, flush: true);
      return await inspectPackageFile(source.path);
    } finally {
      await _deleteQuietly(temp);
    }
  }

  /// 按文件路径预检数据包：解包、校验版本与结构，并把库和附件留在隔离暂存目录。
  ///
  /// 返回的 [RestoreInspection] 只带路径与清单，不持有整包、数据库或附件字节。
  /// 调用方在确认、取消或恢复结束之后调用 `dispose` 清理暂存目录；失败时这里
  /// 自己删除。本次创建的暂存目录位于系统临时目录下，前缀为 [restoreStagingPrefix]。
  Future<RestoreInspection> inspectPackageFile(String path) async {
    final currentSchema = schemaVersion;
    final currentBudget = budget;
    final now = clock().toUtc();
    Directory? workDir;
    try {
      workDir = await _createStagingDirectory();
      return await Isolate.run(
        () => _inspectPackageInIsolate(
          packagePath: path,
          stagingPath: workDir!.path,
          schemaVersion: currentSchema,
          budget: currentBudget,
          now: now,
        ),
      );
    } catch (error) {
      if (workDir != null) await _deleteQuietly(workDir);
      if (error is BackupException) rethrow;
      throw BackupException('数据包校验失败，原数据未改动。', detail: '$error');
    }
  }

  static Future<RestoreInspection> _inspectPackageInIsolate({
    required String packagePath,
    required String stagingPath,
    required int schemaVersion,
    required PackageBudget budget,
    required DateTime now,
  }) async {
    final source = File(packagePath);
    if (!await source.exists()) {
      throw const BackupException('找不到要恢复的数据包');
    }
    final packageBytes = await source.length();
    if (packageBytes > budget.maxPackageBytes) {
      final problem = budget.problem(
        packageBytes: packageBytes,
        entries: const [],
      );
      if (problem != null) throw BackupException(problem);
    }
    InputFileStream? input;
    try {
      input = InputFileStream(packagePath);
      final Archive archive;
      final files = <String, ArchiveFile>{};
      var entryCount = 0;
      try {
        // Archive.files 会合并同名条目。目录也占用条目预算，跳过前先计数。
        archive = ZipDecoder().decodeStream(
          input,
          callback: (file) {
            if (++entryCount > budget.maxEntries) {
              throw BackupException('数据包超过条目数上限 ${budget.maxEntries}，没有读取。');
            }
            if (file.isDirectory) return;
            if (files.containsKey(file.name)) {
              throw BackupException('数据包包含重复条目：${file.name}');
            }
            files[file.name] = file;
          },
        );
      } on BackupException {
        rethrow;
      } catch (_) {
        throw const BackupException('这个文件不是知新导出的 zip 数据包');
      }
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
      if (problem != null) throw BackupException(problem);

      // 阅读页计入解压预算，恢复只提取数据库和清单逐项指明的附件。
      final manifestFile = files[manifestEntryName];
      if (manifestFile == null) {
        throw const BackupException('数据包缺少备份清单', detail: '缺少 manifest.json');
      }
      // 清单只含版本、摘要和条目元数据，不能按整包预算一次展开到内存。
      if (manifestFile.size > 16 * 1024 * 1024) {
        throw const BackupException('数据包清单超过 16 MiB');
      }
      final manifest = _readManifestFile(manifestFile);
      if (manifest.schemaVersion != schemaVersion) {
        final hint = manifest.schemaVersion > schemaVersion
            ? '请先更新应用再恢复。'
            : '此包无法导入，请保留原件。';
        throw BackupException(
          '数据包是 schema v${manifest.schemaVersion}，当前只接受 v$schemaVersion；$hint',
        );
      }

      final dbFile = files[dbEntryName];
      if (dbFile == null || dbFile.size <= 0) {
        throw const BackupException('数据包中没有可用的学习数据库', detail: 'zhixin.db 不可用');
      }
      final hasReadingPage = files.containsKey(readingPageEntryName);
      final archiveAssets =
          <String, ({ArchiveFile file, String sha256, String relativePath})>{};
      for (final entry in files.entries) {
        if (entry.key == manifestEntryName ||
            entry.key == dbEntryName ||
            entry.key == readingPageEntryName) {
          continue;
        }
        final hash = manifest.assets[entry.key];
        if (hash == null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
          throw const BackupException('附件路径或清单不合法');
        }
        // 只认可阅读页生成器使用的固定扩展名，恢复到本机时仍以哈希为唯一文件名。
        final canonical = assetZipPath(hash);
        final validPath =
            entry.key == canonical ||
            (hasReadingPage && isReadingAssetPath(entry.key, hash));
        if (!validPath || archiveAssets.containsKey(canonical)) {
          throw const BackupException('附件路径或清单不合法');
        }
        archiveAssets[canonical] = (
          file: entry.value,
          sha256: hash,
          relativePath: '$assetsEntryDir/${assetRelativePath(hash)}',
        );
      }
      if (archiveAssets.length != manifest.assetCount) {
        throw const BackupException('备份缺少附件');
      }

      final stagedDbPath = p.join(stagingPath, 'staged.db');
      await _extractArchiveFile(dbFile, stagedDbPath);
      await StagedRestoreValidator(schemaVersion: schemaVersion).validate(
        path: stagedDbPath,
        manifestSchemaVersion: manifest.schemaVersion,
      );
      final checked = openReadOnlyDatabase(stagedDbPath);
      late final ReferenceReport referenceReport;
      try {
        final hashes = await AssetStore.currentHashes(
          checked,
          includeDeleted: true,
        );
        final retained = await AssetStore.retainedHashes(checked, now: now);
        final manifestHashes = manifest.assets.values.toSet();
        if (!manifestHashes.containsAll(retained) ||
            !hashes.containsAll(manifestHashes)) {
          throw const BackupException('附件清单与数据库引用不一致');
        }
        // 包里的库可能带着导出前或跨设备合并后的悬空引用：只记进恢复报告，
        // 不因此拒绝整包（清单 B23）。
        referenceReport = await checkReferences(checked);
      } finally {
        await checked.close();
      }
      final counts = await _countRows(stagedDbPath);
      final databaseBytes = await File(stagedDbPath).length();
      final databaseSha256 = await _sha256OfFile(File(stagedDbPath));
      final stagedAssets = <String, RestoreAsset>{};
      for (final entry in archiveAssets.entries) {
        final target = _stagedAttachmentPath(
          stagingPath,
          entry.value.relativePath,
        );
        await _extractArchiveFile(entry.value.file, target);
        if (await _sha256OfFile(File(target)) != entry.value.sha256) {
          throw const BackupException('附件校验失败');
        }
        final actual = await File(target).length();
        if (actual != entry.value.file.size) {
          throw const BackupException('附件大小与清单不一致');
        }
        stagedAssets[entry.key] = RestoreAsset(
          relativePath: entry.value.relativePath,
          stagedPath: target,
          bytes: actual,
          sha256: entry.value.sha256,
        );
      }
      return RestoreInspection(
        schemaVersion: manifest.schemaVersion,
        appVersion: manifest.appVersion,
        exportedAt: manifest.exportedAt,
        stagingDirectory: stagingPath,
        databasePath: stagedDbPath,
        databaseByteLength: databaseBytes,
        databaseSha256: databaseSha256,
        assets: stagedAssets,
        expectedRows: counts,
        referenceReport: referenceReport,
        manifestReferenceReport: manifest.referenceReport,
      );
    } on BackupException {
      rethrow;
    } on FormatException catch (error) {
      throw BackupException('数据包校验失败，原数据未改动。', detail: '$error');
    } catch (error) {
      throw BackupException('数据包校验失败，原数据未改动。', detail: '$error');
    } finally {
      try {
        await input?.close();
      } catch (_) {
        // 输入句柄关闭失败不会让已经校验过的暂存文件失效，交给系统回收。
      }
    }
  }

  /// 用预检过的包覆盖当前数据；失败时回滚到恢复前的库与图片。
  ///
  /// [inspection] 是 [inspectPackage] 或 [inspectPackageFile] 的产物：库与附件
  /// 已经按同一套预算、路径与哈希规则校验并留在隔离暂存目录。恢复先重新核对
  /// 暂存文件的长度与哈希，再按路径复制替换，不把文件整份读进内存。无论成功、
  /// 失败还是调用方取消，返回前都会清理这个预检产物的暂存目录。
  ///
  /// 成功返回重新打开的连接，调用方用它替换旧的连接。期间把阶段写进
  /// [RestoreJournal]，进程中断也能在下次启动回到恢复前的数据。失败分两种：
  /// 替换开始之前失败时当前库没有被改过，只清阶段记录；正式库关闭之后失败时
  /// 把回滚目录里的库与附件放回去，回滚也没有完成时把原因连同原始错误一起带进
  /// [BackupException]，并保留阶段记录与回滚副本。
  Future<RawDatabase> restorePackage(
    RestoreInspection inspection, {
    required RawDatabase currentDb,
    Future<void> Function(RawDatabase)? acceptCloud,
    required Future<RawDatabase> Function() openDb,
  }) async {
    try {
      final databasePath = inspection.databasePath;
      final databaseByteLength = inspection.databaseByteLength;
      final databaseSha256 = inspection.databaseSha256;
      final assets = {
        for (final entry in inspection.assets.entries)
          entry.key: (
            path: entry.value.stagedPath,
            bytes: entry.value.bytes,
            sha256: entry.value.sha256,
          ),
      };
      await Isolate.run(
        () => _verifyStagedInspectionAt(
          databasePath: databasePath,
          databaseByteLength: databaseByteLength,
          databaseSha256: databaseSha256,
          assets: assets,
        ),
      );
      return await _restorePackage(
        inspection,
        currentDb: currentDb,
        acceptCloud: acceptCloud,
        openDb: openDb,
      );
    } on BackupException {
      rethrow;
    } catch (error) {
      throw BackupException('预检的暂存文件无法核对，原数据未改动；请重新选择数据包。', detail: '$error');
    } finally {
      await inspection.dispose();
    }
  }

  Future<RawDatabase> _restorePackage(
    RestoreInspection inspection, {
    required RawDatabase currentDb,
    Future<void> Function(RawDatabase)? acceptCloud,
    required Future<RawDatabase> Function() openDb,
  }) async {
    final journal = RestoreJournal(filesDir);
    final rollbackDir = p.join(
      filesDir,
      '.restore-${clock().millisecondsSinceEpoch}',
    );
    var phase = _RestorePhase.snapshotting;
    RawDatabase? reopened;
    try {
      await _writeJournal(
        journal,
        RestoreStage.snapshotting,
        rollbackDir,
        inspection.schemaVersion,
      );
      await currentDb.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      final currentDbPath = dbPath;
      final currentFilesDir = filesDir;
      await Isolate.run(
        () => _snapshotCurrentAt(currentDbPath, currentFilesDir, rollbackDir),
      );

      await _writeJournal(
        journal,
        RestoreStage.replacing,
        rollbackDir,
        inspection.schemaVersion,
      );
      await currentDb.close();
      phase = _RestorePhase.replacing;

      final nextDatabasePath = inspection.databasePath;
      final nextAssets = {
        for (final entry in inspection.assets.entries)
          entry.value.relativePath: entry.value.stagedPath,
      };
      await Isolate.run(
        () => _replaceDatabaseAndImages(
          dbPath: currentDbPath,
          filesDir: currentFilesDir,
          databasePath: nextDatabasePath,
          assets: nextAssets,
        ),
      );

      await _writeJournal(
        journal,
        RestoreStage.reopening,
        rollbackDir,
        inspection.schemaVersion,
      );
      final opened = await openDb();
      reopened = opened;
      phase = _RestorePhase.reopening;

      // 重新打开后核对核心表行数：包里的库在替换或复制时被截断、或打开时
      // 落到新建的空库，这里会发现并退回恢复前的数据，而不是把空库当成功。
      final actual = await _countRowsOf(opened);
      for (final entry in inspection.expectedRows.entries) {
        if ((actual[entry.key] ?? 0) < entry.value) {
          throw BackupException('恢复后的数据不完整（${entry.key} 少了记录），已退回原来的数据');
        }
      }

      if (acceptCloud == null) {
        await SyncRepository(opened, clock: clock).markRestored();
      } else {
        await acceptCloud(opened);
      }

      // 先持久化数据已经提交，再清理回滚副本。进程若在清理期间退出，
      // 下次启动只清理残留文件，不会用旧快照覆盖已经验证的新数据。完成标记
      // 落盘之后的清理都自行吞掉失败，所以这里不再有另一条“假失败”分支。
      await _writeJournal(
        journal,
        RestoreStage.committed,
        rollbackDir,
        inspection.schemaVersion,
      );
      await _clearJournal(journal, rollbackDir);
      return opened;
    } catch (error) {
      if (phase == _RestorePhase.snapshotting) {
        await _clearJournal(journal, rollbackDir);
        if (error is BackupException) rethrow;
        throw BackupException('恢复失败，原数据未改动。', detail: '$error');
      }
      throw await _failReplace(
        error,
        journal: journal,
        rollbackDir: rollbackDir,
        openDb: openDb,
        reopened: reopened,
      );
    }
  }

  /// 替换开始之后的失败：关掉新连接、把快照放回去，并把失败原因带进异常。
  ///
  /// 返回要抛出的 [BackupException]，不在内部吞掉回滚失败：回滚没有完成时保留
  /// 阶段记录与回滚副本，原因写进 `detail`，下次启动仍会按阶段记录继续回滚。
  Future<BackupException> _failReplace(
    Object error, {
    required RestoreJournal journal,
    required String rollbackDir,
    required Future<RawDatabase> Function() openDb,
    required RawDatabase? reopened,
  }) async {
    String? closeProblem;
    if (reopened != null) {
      try {
        await reopened.close();
      } catch (error) {
        closeProblem = '关闭替换后打开的连接失败：$error';
      }
    }
    final rollbackProblem = await _rollback(rollbackDir, openDb);
    if (rollbackProblem == null) {
      await _clearJournal(journal, rollbackDir);
      return BackupException(
        '恢复失败，已退回原来的数据。',
        detail: _failureDetail(error, [?closeProblem]),
      );
    }
    return BackupException(
      '恢复失败，回滚也没有完成；当前文件与回滚副本均已保留，请先检查恢复目录。',
      detail: _failureDetail(error, [?closeProblem, rollbackProblem]),
    );
  }

  /// 失败说明：原始错误在前，回滚与关闭的补充说明依次跟在后面。
  String _failureDetail(Object error, List<String> notes) =>
      ['$error', ...notes].join('；');

  /// 启动时调用：上一次恢复若没走完，回到恢复前的库与图片。
  ///
  /// 返回是否真的回滚了数据；阶段还停在替换之前时，正式库没有被改过，
  /// 只清掉半成品与阶段记录。
  Future<bool> recoverInterruptedRestore() async {
    final journal = RestoreJournal(filesDir);
    RestoreJournalEntry? entry;
    try {
      entry = await journal.read();
    } on RestoreJournalCorruptException catch (error) {
      // 阶段不明时，不能判断正式库是否已替换，因此保留全部回滚文件。
      throw BackupException('恢复阶段记录损坏，回滚副本已保留，请先检查恢复目录。', detail: '$error');
    }
    if (entry == null) {
      // 阶段记录不存在时，正式库尚未进入替换阶段，或上次已完成清理。
      await _cleanStaleRestoreFiles();
      return false;
    }

    if (entry.manifestSchemaVersion != schemaVersion) {
      throw const BackupException('恢复记录的数据库版本与当前版本不符，已保留当前文件与回滚副本。');
    }
    var rolledBack = false;
    final rollbackDir = _checkedRollbackDir(entry.rollbackDir);
    if (entry.mayHaveReplacedData) {
      rolledBack = await _restoreSnapshot(rollbackDir);
      if (!rolledBack) {
        throw const BackupException('恢复中断且回滚快照不完整；当前文件与回滚副本均已保留，请先检查恢复目录。');
      }
    }
    if (!await _clearJournal(journal, rollbackDir)) {
      throw const BackupException('恢复状态已确认，但阶段记录无法清理；回滚副本已保留。');
    }
    await _cleanStaleRestoreFiles();
    return rolledBack;
  }

  /// 暂存目录的回收宽限期。
  static const Duration staleStagingAge = Duration(hours: 24);

  /// 只在当前空间内回收中断的云备份导出，不扫描用户选择的本地导出位置。
  Future<int> cleanStaleExportDirectories({bool Function()? shouldStop}) async {
    final root = Directory(filesDir);
    final cutoff = clock().subtract(staleStagingAge);
    var removed = 0;
    try {
      if (await FileSystemEntity.type(root.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return 0;
      }
      await for (final entry in root.list(followLinks: false)) {
        if (shouldStop?.call() == true) break;
        if (entry is! Directory ||
            !_exportName.hasMatch(p.basename(entry.path))) {
          continue;
        }
        if (_activeExports.contains(p.normalize(entry.absolute.path))) continue;
        if (await _removeExportStage(entry, cutoff: cutoff)) removed++;
      }
    } on FileSystemException {
      // 当前空间不可读时留到下一次维护。
    }
    return removed;
  }

  // 只删除导出器创建的普通文件与空目录，遇到链接或额外内容时保留整个目录。
  static Future<bool> _removeExportStage(
    Directory stage, {
    DateTime? cutoff,
  }) async {
    try {
      if (await FileSystemEntity.type(stage.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return false;
      }
      if (cutoff != null && (await stage.stat()).modified.isAfter(cutoff)) {
        return false;
      }
      final entries = await stage.list(followLinks: false).take(2).toList();
      if (entries.isEmpty && cutoff != null) return false;
      if (entries.isNotEmpty) {
        if (entries.length != 1) return false;
        final file = entries.single;
        if (file is! File || p.basename(file.path) != _partialName) {
          return false;
        }
        if (cutoff != null && (await file.stat()).modified.isAfter(cutoff)) {
          return false;
        }
        await file.delete();
      }
      await stage.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// 后台维护时清理导出与预检残留的隔离暂存目录。
  ///
  /// 暂存目录位于系统临时目录下，进程被系统回收或 [RestoreInspection.dispose]
  /// 删除失败时会留下来；这里按 [restoreStagingPrefix] 前缀与最后修改时间扫描，
  /// 只删除超过 [staleStagingAge] 的目录，本次新建的不动。删除失败只跳过当前项，
  /// 返回实际删除的数量。[root] 只用于测试，生产传空即扫描系统临时目录。
  Future<int> cleanStaleStagingDirectories({
    Directory? root,
    bool Function()? shouldStop,
  }) async {
    final cutoff = clock().subtract(staleStagingAge);
    var removed = await cleanStaleExportDirectories(shouldStop: shouldStop);
    if (shouldStop?.call() == true) return removed;
    try {
      final temp = root ?? Directory.systemTemp;
      if (!await temp.exists()) return removed;
      await for (final entity in temp.list(followLinks: false)) {
        // 关闭空间会等待维护完成。系统缓存可能有大量无关文件，退出时停止枚举。
        if (shouldStop?.call() == true) break;
        if (entity is! Directory) continue;
        if (!_restoreName.hasMatch(p.basename(entity.path))) continue;
        try {
          final modified = (await entity.stat()).modified;
          if (modified.isAfter(cutoff)) continue;
          if (shouldStop?.call() == true) break;
          await entity.delete(recursive: true);
          removed++;
        } on FileSystemException {
          // 仍被占用或删除失败时留到下一轮维护。
        }
      }
    } on FileSystemException {
      // 临时目录不可读时跳过本次清理，不影响启动。
    }
    return removed;
  }

  /// 清掉没写完的阶段记录、残留的回滚目录与替换用的临时文件。
  Future<void> _cleanStaleRestoreFiles() async {
    final incoming = File('$dbPath.incoming');
    if (await incoming.exists()) await incoming.delete();
    final dir = Directory(filesDir);
    if (!await dir.exists()) return;
    await for (final entity in dir.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is Directory && name.startsWith('.restore-')) {
        await _deleteQuietly(entity);
      } else if (entity is File && name.startsWith('.restore-journal.tmp-')) {
        try {
          await entity.delete();
        } catch (_) {
          // 临时阶段文件没有替换正式库，不影响后续启动。
        }
      }
    }
  }

  String _checkedRollbackDir(String path) {
    final root = p.normalize(p.absolute(filesDir));
    final candidate = p.normalize(p.absolute(path));
    if (!p.isWithin(root, candidate) ||
        !p.basename(candidate).startsWith('.restore-')) {
      throw const BackupException('恢复阶段记录中的回滚目录无效；现有文件已保留。');
    }
    return candidate;
  }

  Future<void> _writeJournal(
    RestoreJournal journal,
    RestoreStage stage,
    String rollbackDir,
    int manifestSchemaVersion,
  ) async {
    try {
      await journal.write(
        RestoreJournalEntry(
          stage: stage,
          rollbackDir: rollbackDir,
          startedAt: clock().toUtc().toIso8601String(),
          manifestSchemaVersion: manifestSchemaVersion,
        ),
      );
    } catch (error) {
      throw BackupException('恢复无法记录阶段，已中止。', detail: '$error');
    }
  }

  Future<bool> _clearJournal(RestoreJournal journal, String rollbackDir) async {
    try {
      await journal.clear();
    } catch (_) {
      // 阶段文件删不掉时保留回滚副本，让下次启动继续判断。
      return false;
    }
    await _deleteQuietly(Directory(rollbackDir));
    return true;
  }

  static BackupManifest _readManifestFile(ArchiveFile file) {
    final bytes = file.readBytes();
    if (bytes == null) {
      throw const BackupException('数据包缺少备份清单', detail: '缺少 manifest.json');
    }
    try {
      return BackupManifest.parse(bytes);
    } on FormatException catch (error) {
      throw BackupException('备份清单不完整，无法读取。', detail: error.message);
    }
  }

  /// 把一个条目按文件流解到暂存路径；只写调用方选定的文件名，不使用包内路径。
  static Future<void> _extractArchiveFile(ArchiveFile file, String path) async {
    try {
      await File(path).parent.create(recursive: true);
      final output = OutputFileStream(path);
      try {
        file.writeContent(output);
      } finally {
        output.closeSync();
      }
      if (await File(path).length() != file.size) {
        throw const FormatException('解压后的字节数与条目记录不一致');
      }
    } on FileSystemException catch (error) {
      throw BackupException('数据包暂存写入失败，可能是磁盘空间不足；原数据未改动。', detail: '$error');
    }
  }

  static String _stagedAttachmentPath(String stagingPath, String relativePath) {
    final root = p.normalize(p.absolute(stagingPath));
    final target = p.normalize(p.absolute(p.join(root, relativePath)));
    if (!p.isWithin(root, target)) {
      throw BackupException('附件路径超出允许的暂存目录：$relativePath');
    }
    return target;
  }

  static Future<Map<String, int>> _countRows(String path) async {
    final db = openReadOnlyDatabase(path);
    try {
      return await versionedRowCounts(db);
    } finally {
      await db.close();
    }
  }

  /// 按文件流算哈希：大附件不再整份读进内存再算。
  static Future<String> _sha256OfFile(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  Future<Map<String, int>> _countRowsOf(RawExecutor db) =>
      versionedRowCounts(db);

  static Future<void> _snapshotCurrentAt(
    String dbPath,
    String filesDir,
    String rollbackDir,
  ) async {
    await Directory(rollbackDir).create(recursive: true);
    if (await File(dbPath).exists()) {
      await File(dbPath).copy(p.join(rollbackDir, dbEntryName));
    }
    final imagesDir = Directory(p.join(filesDir, imagesEntryDir));
    final imagesBackup = Directory(p.join(rollbackDir, imagesEntryDir));
    await imagesBackup.create(recursive: true);
    if (await imagesDir.exists()) {
      await _copyDirectory(imagesDir.path, imagesBackup.path);
    }
    final assetsDir = Directory(p.join(filesDir, assetsEntryDir));
    final assetsBackup = Directory(p.join(rollbackDir, assetsEntryDir));
    await assetsBackup.create(recursive: true);
    if (await assetsDir.exists()) {
      await _copyDirectory(assetsDir.path, assetsBackup.path);
    }
  }

  static Future<void> _verifyStagedInspectionAt({
    required String databasePath,
    required int databaseByteLength,
    required String databaseSha256,
    required Map<String, ({String path, int bytes, String sha256})> assets,
  }) async {
    final database = File(databasePath);
    if (!await database.exists() ||
        await database.length() != databaseByteLength ||
        await _sha256OfFile(database) != databaseSha256) {
      throw const BackupException('预检的暂存数据库不完整，原数据未改动；请重新选择数据包。');
    }
    for (final entry in assets.entries) {
      final file = File(entry.value.path);
      if (!await file.exists() ||
          await file.length() != entry.value.bytes ||
          await _sha256OfFile(file) != entry.value.sha256) {
        throw BackupException('预检的暂存附件不完整（${entry.key}），原数据未改动；请重新选择数据包。');
      }
    }
  }

  static Future<void> _replaceDatabaseAndImages({
    required String dbPath,
    required String filesDir,
    required String databasePath,
    required Map<String, String> assets,
  }) async {
    await _installDatabaseAt(
      dbPath,
      (incoming) => File(databasePath).copy(incoming.path),
    );
    final imagesDir = Directory(p.join(filesDir, imagesEntryDir));
    if (await imagesDir.exists()) await imagesDir.delete(recursive: true);
    final assetsDir = Directory(p.join(filesDir, assetsEntryDir));
    if (await assetsDir.exists()) await assetsDir.delete(recursive: true);
    final assetsRoot = p.normalize(p.absolute(assetsDir.path));
    for (final entry in assets.entries) {
      final target = p.normalize(p.absolute(p.join(filesDir, entry.key)));
      if (!p.isWithin(assetsRoot, target)) {
        throw BackupException('恢复附件路径超出允许目录：${entry.key}');
      }
      final file = File(target);
      await file.parent.create(recursive: true);
      await File(entry.value).copy(file.path);
    }
  }

  /// 原子替换正式库：先把新库写进同目录的 `.incoming`，删掉旧的 side 文件，
  /// 再重命名发布；任何时刻正式库要么是旧的完整文件，要么是新的完整文件，不会
  /// 出现“删掉了还没拷完”的空窗。
  ///
  /// 恢复与回滚共用这一处，写入方式由 [write] 决定：恢复复制预检产物里的暂存库，
  /// 回滚复制快照里的库。`.incoming` 与正式库在同一个目录，重命名因此是原子的。
  static Future<void> _installDatabaseAt(
    String dbPath,
    Future<void> Function(File incoming) write,
  ) async {
    final incoming = File('$dbPath.incoming');
    if (await incoming.exists()) await incoming.delete();
    await write(incoming);
    for (final suffix in zhixinDbSideFiles) {
      final file = File('$dbPath$suffix');
      if (await file.exists()) await file.delete();
    }
    await incoming.rename(dbPath);
  }

  /// 把回滚目录里的库与图片放回去并重新打开；返回没有完成的原因，空表示成功。
  ///
  /// 原因交给调用方写进 [BackupException]，不再吞掉：回滚失败与替换失败同样
  /// 重要，用户需要知道当前文件与回滚副本都还在。
  Future<String?> _rollback(
    String rollbackDir,
    Future<RawDatabase> Function() openDb,
  ) async {
    final bool restored;
    try {
      final currentDbPath = dbPath;
      final currentFilesDir = filesDir;
      restored = await Isolate.run(
        () => _restoreSnapshotAt(
          dbPath: currentDbPath,
          filesDir: currentFilesDir,
          rollbackDir: rollbackDir,
        ),
      );
    } catch (error) {
      return '回滚快照没有放回去：$error';
    }
    if (!restored) return '回滚目录里的库或附件不完整（$rollbackDir）';
    try {
      await openDb();
    } catch (error) {
      // 原文件已经放回去了；打不开只影响本次进程，下次启动会重新打开。
      return '回滚后的库打不开：$error';
    }
    return null;
  }

  /// 把完整回滚目录里的库与图片放回去；不完整时保留当前文件与快照。
  Future<bool> _restoreSnapshot(String rollbackDir) => _restoreSnapshotAt(
    dbPath: dbPath,
    filesDir: filesDir,
    rollbackDir: rollbackDir,
  );

  static Future<bool> _restoreSnapshotAt({
    required String dbPath,
    required String filesDir,
    required String rollbackDir,
  }) async {
    final rollbackDb = File(p.join(rollbackDir, dbEntryName));
    final imagesBackup = Directory(p.join(rollbackDir, imagesEntryDir));
    if (!await rollbackDb.exists() || !await imagesBackup.exists()) {
      return false;
    }

    await _installDatabaseAt(
      dbPath,
      (incoming) => rollbackDb.copy(incoming.path),
    );

    final imagesDir = Directory(p.join(filesDir, imagesEntryDir));
    if (await imagesDir.exists()) await imagesDir.delete(recursive: true);
    await _copyDirectory(imagesBackup.path, imagesDir.path);
    final assetsBackup = Directory(p.join(rollbackDir, assetsEntryDir));
    final assetsDir = Directory(p.join(filesDir, assetsEntryDir));
    if (await assetsDir.exists()) await assetsDir.delete(recursive: true);
    if (await assetsBackup.exists()) {
      await _copyDirectory(assetsBackup.path, assetsDir.path);
    }
    return true;
  }

  static Future<void> _copyDirectory(String from, String to) async {
    final source = Directory(from);
    final target = Directory(to);
    await target.create(recursive: true);
    await for (final entity in source.list(
      recursive: true,
      followLinks: false,
    )) {
      final rel = p.relative(entity.path, from: from);
      final dest = p.join(to, rel);
      if (entity is Directory) {
        await Directory(dest).create(recursive: true);
      } else if (entity is File) {
        await Directory(p.dirname(dest)).create(recursive: true);
        await entity.copy(dest);
      }
    }
  }

  static Future<void> _deleteQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {
      // 清理失败不影响数据正确性。
    }
  }
}

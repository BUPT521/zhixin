import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../data/backup/data_package_service.dart';
import '../domain/models/server_models.dart';
import '../domain/rules/package_budget.dart';
import '../domain/rules/schema_version.dart';
import '../domain/rules/time_policy.dart';
import 'account_service.dart';

/// 云端整库备份：将 `.zhixin.zip` 本地导出包上传至服务端、列出、下载与删除。
///
/// 上传与下载都不把整包读进内存：上传先分块算哈希再从文件流发送，下载边收边写
/// 临时文件并在流上核对校验值。临时文件在成功与失败路径上都会删除。
class CloudBackupService {
  CloudBackupService({
    required this.account,
    required this.packages,
    required this.filesDir,
    required this.clock,
  });

  final AccountService account;
  final DataPackageService packages;
  final String filesDir;
  final Clock clock;

  static final Set<String> _activePaths = {};

  static String _pathKey(String path) => p.normalize(p.absolute(path));

  /// 列出云端备份，新的在前；没有登录时抛出 [AccountSignedOut]。
  Future<List<ServerBackup>> list() =>
      account.call((client, token) => client.backupList(token));

  /// 上传当前空间整库 `.zhixin.zip` 备份：先导出本地包，再按文件流上传。
  Future<ServerBackup> upload() async {
    await _sweepTemporaryFiles();
    final file = File(_temporaryPath('cloud_backup'));
    final key = _pathKey(file.path);
    _activePaths.add(key);
    try {
      await packages.exportPackageTo(file.path);
      final sha = await _sha256OfFile(file);
      return await account.call(
        (client, token) => client.backupUpload(
          token,
          file: file,
          sha256: sha,
          schemaVersion: zhixinSchemaVersion,
          deviceName: account.deviceName,
        ),
      );
    } finally {
      await _deleteQuietly(file);
      _activePaths.remove(key);
    }
  }

  /// 下载一份备份到临时文件，边收边核对校验值，超过本机接收上限时提前停下。
  Future<File> download(String id) async {
    await _sweepTemporaryFiles();
    final file = File(_temporaryPath('cloud_download'));
    final key = _pathKey(file.path);
    _activePaths.add(key);
    try {
      await account.call(
        (client, token) => client.backupDownloadTo(
          token,
          id,
          file,
          maxBytes: dataPackageMaxBytes,
        ),
      );
      return file;
    } catch (_) {
      await _deleteQuietly(file);
      rethrow;
    } finally {
      _activePaths.remove(key);
    }
  }

  Future<void> delete(String id, {required String password}) => account.call(
    (client, token) => client.backupDelete(token, id, password: password),
  );

  Future<void> deleteAll({required String password}) => account.call(
    (client, token) => client.deleteAllBackups(token, password: password),
  );

  Future<String> _sha256OfFile(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  String _temporaryPath(String prefix) {
    final stamp = clock().millisecondsSinceEpoch;
    final suffix = _random
        .nextInt(0x7fffffff)
        .toRadixString(16)
        .padLeft(8, '0');
    return p.join(filesDir, '${prefix}_${stamp}_$suffix.zip');
  }

  static final Random _random = Random();
  static final _temporaryName = RegExp(
    r'^cloud_(backup|download)_\d+_[0-9a-f]{8}\.zip(\.partial)?$',
  );

  Future<void> _sweepTemporaryFiles() async {
    await packages.cleanStaleExportDirectories();
    try {
      final directory = Directory(filesDir);
      if (!await directory.exists()) return;
      // 下载返回后，恢复预检可能仍在读取文件。只回收上次异常退出的旧包。
      final cutoff = clock().subtract(DataPackageService.staleStagingAge);
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!_temporaryName.hasMatch(p.basename(entity.path))) continue;
        if (_activePaths.contains(_pathKey(entity.path))) continue;
        try {
          if ((await entity.stat()).modified.isAfter(cutoff)) continue;
        } catch (_) {
          continue;
        }
        await _deleteQuietly(entity);
      }
    } catch (_) {}
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../data/backup/data_package_service.dart';
import '../data/cloud/server_client.dart';
import '../domain/models/server_models.dart';
import '../domain/rules/package_budget.dart';
import '../domain/rules/schema_version.dart';
import '../domain/rules/time_policy.dart';
import 'account_service.dart';

/// 云端整库备份：将 `.zhixin.zip` 本地导出包上传至服务端、列出、下载与删除。
///
/// 上传与下载都不把整包读进内存：上传先分块算哈希再从文件流发送，下载边收边写
/// 临时文件并在流上核对校验值。大包中断时保留快照供用户选择续传。
class CloudBackupService {
  CloudBackupService({
    required this.account,
    required this.packages,
    required this.filesDir,
    required this.clock,
    this.transferActivity,
  });

  final AccountService account;
  final DataPackageService packages;
  final String filesDir;
  final Clock clock;
  final void Function(Object owner, bool active)? transferActivity;

  static final Set<String> _activePaths = {};

  static String _pathKey(String path) => p.normalize(p.absolute(path));

  /// 列出云端备份，新的在前；没有登录时抛出 [AccountSignedOut]。
  Future<List<ServerBackup>> list() =>
      account.call((client, token) => client.backupList(token));

  /// 上传当前空间整库 `.zhixin.zip` 备份：先导出本地包，再按文件流上传。
  Directory get _parts => Directory(p.join(filesDir, '.sync-transfer'));
  File get _pending => File(p.join(_parts.path, 'backup.zip'));
  File get _pendingHash => File(p.join(_parts.path, 'backup.sha256'));
  Future<void> _clearPending() async {
    await _deleteQuietly(_pending);
    await _deleteQuietly(_pendingHash);
  }

  Future<bool> hasPendingUpload() async {
    if (!await _pending.exists()) return false;
    if (!await _pendingHash.exists() ||
        (await _pending.lastModified()).isBefore(
          clock().subtract(const Duration(hours: 2)),
        )) {
      if (!_activePaths.contains(_pathKey(_pending.path))) {
        await _clearPending();
      }
      return false;
    }
    return true;
  }

  Future<ServerBackup> upload({bool resume = false}) async {
    final epoch = account.identityEpoch;
    await _sweepTemporaryFiles();
    var file = File(_temporaryPath('cloud_backup'));
    final lock = _pathKey(_pending.path);
    if (!_activePaths.add(lock)) throw StateError('正在上传备份');
    final key = _pathKey(file.path);
    _activePaths.add(key);
    try {
      final String sha;
      if (resume) {
        if (!await hasPendingUpload()) throw StateError('上次的备份已经过期，请重新上传当前数据');
        file = _pending;
        sha = await _sha256OfFile(file);
        if (await _pendingHash.readAsString() != sha) {
          await _clearPending();
          throw const FormatException('暂存的备份已损坏，请重新上传当前数据');
        }
      } else {
        await packages.exportPackageTo(file.path, includeReadingPage: false);
        sha = await _sha256OfFile(file);
        await _clearPending();
        if (await file.length() > ServerClient.resumableUploadThreshold) {
          await _parts.create(recursive: true);
          await _pendingHash.writeAsString(sha, flush: true);
          file = await file.rename(_pending.path);
        }
      }
      final bytes = await file.length();
      if (epoch != account.identityEpoch) throw StateError('账号已变化，请重新备份');
      transferActivity?.call(key, true);
      final result = await account.call(
        (client, token) => client.backupUpload(
          token,
          file: file,
          sha256: sha,
          schemaVersion: zhixinSchemaVersion,
          deviceName: account.deviceName,
        ),
      );
      if (result.sha256 != sha ||
          result.size != bytes ||
          result.schemaVersion != zhixinSchemaVersion ||
          result.id.isEmpty) {
        throw const FormatException('云端备份回执与本机文件不一致');
      }
      if (file.path == _pending.path) await _clearPending();
      return result;
    } finally {
      transferActivity?.call(key, false);
      _activePaths.remove(lock);
      if (file.path != _pending.path) await _deleteQuietly(file);
      _activePaths.remove(key);
    }
  }

  /// 下载一份备份到临时文件，边收边核对校验值，超过本机接收上限时提前停下。
  Future<File> download(
    String id, {
    ServerBackup? expected,
    RequestCancelToken? cancelToken,
  }) async {
    final epoch = account.identityEpoch;
    if (expected != null && expected.id != id) {
      throw const FormatException("备份编号不匹配");
    }
    await _sweepTemporaryFiles();
    final file = File(_temporaryPath('cloud_download'));
    final key = _pathKey(file.path);
    _activePaths.add(key);
    try {
      transferActivity?.call(key, true);
      await account.call((client, token) {
        _checkOwner(epoch);
        return client.backupDownloadTo(
          token,
          id,
          file,
          maxBytes: dataPackageMaxBytes,
          expected: expected,
          resumeDir: _parts,
          cancelToken: cancelToken,
        );
      });
      _checkOwner(epoch);
      return file;
    } catch (_) {
      await _deleteQuietly(file);
      rethrow;
    } finally {
      transferActivity?.call(key, false);
      _activePaths.remove(key);
    }
  }

  void _checkOwner(int epoch) {
    if (account.disposed || account.identityEpoch != epoch) {
      throw const AccountSignedOut();
    }
  }

  /// 另存和恢复都只使用列表里选中的原包。系统选好位置后才会打开源文件，
  /// 等待期间切换账号时撤掉临时文件，避免继续交付上一个账号的数据。
  Future<T> withDownloadedPackage<T>(
    ServerBackup backup,
    Future<T> Function(String path) use,
  ) async {
    final epoch = account.identityEpoch;
    final cancel = RequestCancelToken();
    File? source;
    final changes = account.syncSettingsChanges.listen((_) {
      if (epoch == account.identityEpoch) return;
      cancel.cancel();
      final file = source;
      if (file != null) unawaited(_deleteQuietly(file));
    });
    try {
      final file = await download(
        backup.id,
        expected: backup,
        cancelToken: cancel,
      );
      source = file;
      _activePaths.add(_pathKey(file.path));
      _checkOwner(epoch);
      final result = await use(file.path);
      _checkOwner(epoch);
      return result;
    } finally {
      await changes.cancel();
      final file = source;
      if (file != null) {
        await _deleteQuietly(file);
        _activePaths.remove(_pathKey(file.path));
      }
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

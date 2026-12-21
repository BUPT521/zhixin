import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import 'reference_report.dart';

/// 预检产物所在隔离暂存目录的系统临时目录前缀。
const String restoreStagingPrefix = 'zhixin_package_check_';

/// 数据包里一个已通过预检、暂存在隔离目录中的附件。
///
/// [relativePath] 与 [stagedPath] 都只是文件路径，恢复按路径流式复制，
/// 不再把附件内容整份放进内存。
class RestoreAsset {
  const RestoreAsset({
    required this.relativePath,
    required this.stagedPath,
    required this.bytes,
    required this.sha256,
  });

  /// 附件在数据目录下的相对路径，形如 `assets/ab/<sha256>`。
  final String relativePath;

  /// 隔离暂存目录里的文件路径。
  final String stagedPath;

  /// 附件解压后的字节数。
  final int bytes;

  /// 清单记录的内容哈希；恢复前会再次核对暂存文件。
  final String sha256;
}

/// 单一 `.zhixin.zip` 本地备份预检产物：包规模、隔离暂存目录中库与附件的路径及预期行数（01 第 7 章）。
///
/// 预检不再返回整包字节，调用方在确认、取消或恢复结束之后调用 [dispose]
/// 清掉暂存目录。恢复入口自己也会在结束后清理，因此重复调用 [dispose] 是安全的。
class RestoreInspection {
  const RestoreInspection({
    required this.schemaVersion,
    required this.appVersion,
    required this.exportedAt,
    required this.stagingDirectory,
    required this.databasePath,
    required this.databaseByteLength,
    required this.databaseSha256,
    required this.expectedRows,
    this.assets = const {},
    this.referenceReport = ReferenceReport.empty,
    this.manifestReferenceReport = ReferenceReport.empty,
  });

  final int schemaVersion;
  final String appVersion;
  final String exportedAt;

  /// 隔离暂存目录的根路径；预检产物销毁后该目录不存在。
  final String stagingDirectory;

  /// 暂存库文件路径；恢复按该路径复制，失败时由原库回滚。
  final String databasePath;

  final int databaseByteLength;
  final String databaseSha256;

  /// 包内条目路径 → 已通过清单、数据库引用与内容哈希核对的附件路径。
  final Map<String, RestoreAsset> assets;
  final Map<String, int> expectedRows;

  /// 预检阶段对包内暂存库重跑引用检查的结果（清单 B23）。
  ///
  /// 外键缺失与 `link` 悬空只记在这里，恢复照常进行，不拒绝整包。
  final ReferenceReport referenceReport;

  /// 导出时写进 `manifest.json` 的引用检查结果；旧包没有这个字段时为空。
  final ReferenceReport manifestReferenceReport;

  int get rowCount => expectedRows.values.fold(0, (sum, value) => sum + value);

  /// 清理预检产出的隔离暂存目录；目录已被恢复入口清理或本来不存在时不做任何事。
  ///
  /// 删除失败不再抛出：残留目录由下一次启动按前缀与最后修改时间清理
  /// （`DataPackageService.cleanStaleStagingDirectories`）。
  Future<void> dispose() async {
    if (stagingDirectory.isEmpty) return;
    final name = p.basename(p.normalize(stagingDirectory));
    if (!name.startsWith(restoreStagingPrefix)) return;
    final path = stagingDirectory;
    try {
      await Isolate.run(() => _deleteStagingDirectory(path));
    } catch (_) {
      // 清理失败不应覆盖预检、取消或恢复本身的结果；残留目录由系统清理。
    }
  }
}

/// 在后台隔离区同步删除暂存目录；大包的库与附件不占用界面线程的事件循环。
void _deleteStagingDirectory(String path) {
  final dir = Directory(path);
  if (dir.existsSync()) dir.deleteSync(recursive: true);
}

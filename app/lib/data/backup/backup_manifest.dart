import 'dart:convert';

export '../../domain/models/backup_error.dart';

/// 数据包里的 `manifest.json`；结构与格式规则见 01 第 7 章。
///
/// 导出与恢复都只处理当前 schema，其他版本的包在恢复入口拒绝。
class BackupManifest {
  const BackupManifest({
    required this.schemaVersion,
    required this.appVersion,
    required this.exportedAt,
    required this.assetCount,
    required this.assets,
  });

  final int schemaVersion;
  final String appVersion;
  final String exportedAt;

  final int assetCount;

  /// 相对 `filesDir` 的附件路径 → sha256。
  final Map<String, String> assets;

  Map<String, Object?> toJson() => {
    'schema_version': schemaVersion,
    'app_version': appVersion,
    'exported_at': exportedAt,
    'asset_count': assetCount,
    'assets': assets,
  };

  factory BackupManifest.fromJson(Map<String, Object?> json) {
    final schemaVersion = json['schema_version'];
    if (schemaVersion is! int) {
      throw FormatException('manifest 缺少 schema_version');
    }
    final appVersion = json['app_version'];
    if (appVersion is! String) {
      throw FormatException('manifest 缺少 app_version');
    }
    final exportedAt = json['exported_at'];
    if (exportedAt is! String) {
      throw FormatException('manifest 缺少 exported_at');
    }

    final assetCount = json['asset_count'];
    if (assetCount is! int) {
      throw FormatException('manifest 缺少 asset_count');
    }
    final rawImages = json['assets'];
    if (rawImages is! Map) {
      throw FormatException('manifest 缺少 assets');
    }
    final assets = <String, String>{};
    rawImages.forEach((key, value) {
      if (key is! String || value is! String) {
        throw FormatException('manifest.assets 格式不对');
      }
      assets[key] = value;
    });

    if (assetCount != assets.length) {
      throw FormatException('asset_count 与 assets 数量不一致');
    }

    return BackupManifest(
      schemaVersion: schemaVersion,
      appVersion: appVersion,
      exportedAt: exportedAt,
      assetCount: assetCount,
      assets: assets,
    );
  }

  static BackupManifest parse(List<int> bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('manifest.json 不是对象');
    }
    return BackupManifest.fromJson(decoded);
  }
}

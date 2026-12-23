import 'dart:convert';

import '../../domain/models/backup_error.dart';
import '../../domain/models/reference_report.dart';

export '../../domain/models/backup_error.dart';

/// 数据包里的 `manifest.json`；结构与格式规则见 01 第 7 章。
///
/// 导出与恢复都只处理当前 schema，其他版本的包在恢复入口拒绝。
class BackupManifest {
  static const currentFormatVersion = 1;

  const BackupManifest({
    required this.schemaVersion,
    required this.appVersion,
    required this.exportedAt,
    required this.assetCount,
    required this.assets,
    this.referenceReport = ReferenceReport.empty,
  });

  final int schemaVersion;
  final String appVersion;
  final String exportedAt;

  final int assetCount;

  /// 相对 `filesDir` 的附件路径 → sha256。
  final Map<String, String> assets;

  /// 导出前跑一次 B11 同款引用检查的结果（清单 B23）。
  ///
  /// 报告只作说明：恢复入口不会因为导出时存在悬空引用就拒绝整包。
  final ReferenceReport referenceReport;

  Map<String, Object?> toJson() => {
    'format_version': currentFormatVersion,
    'schema_version': schemaVersion,
    'app_version': appVersion,
    'exported_at': exportedAt,
    'asset_count': assetCount,
    'assets': assets,
    'reference_report': referenceReport.toJson(),
  };

  factory BackupManifest.fromJson(Map<String, Object?> json) {
    // 新容器可能没有整库或附件清单，先判断格式再读取完整包的字段。
    final format = json['format_version'];
    if (format is! int || format < 1) {
      throw const FormatException('manifest 的 format_version 必须是正整数');
    }
    if (format != currentFormatVersion) {
      throw BackupException('数据包格式 v$format 超出当前支持范围，请先更新应用再恢复。');
    }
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

    final report = json['reference_report'];
    if (report is! Map) {
      throw const FormatException('manifest 缺少有效的 reference_report');
    }
    return BackupManifest(
      schemaVersion: schemaVersion,
      appVersion: appVersion,
      exportedAt: exportedAt,
      assetCount: assetCount,
      assets: assets,
      referenceReport: ReferenceReport.fromJson(report),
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

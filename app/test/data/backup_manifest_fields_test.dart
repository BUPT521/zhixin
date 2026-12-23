import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/backup/backup_manifest.dart';

/// 清单的必填字段：格式版本之外，整库版本、导出时间、附件数量与附件清单缺一
/// 不可，数量与清单对不上也不接受。
void main() {
  Map<String, Object?> manifest() => {
    'format_version': 1,
    'schema_version': 43,
    'app_version': 'test',
    'exported_at': '2026-12-21T00:00:00Z',
    'asset_count': 1,
    'assets': {'assets/ab/${'a' * 64}': 'a' * 64},
    'reference_report': const {
      'issues': <Object?>[],
      'total': 0,
      'truncated': false,
    },
  };

  test('清单缺少整库或附件字段时逐项指出缺哪个字段', () {
    for (final field in [
      'format_version',
      'reference_report',
      'schema_version',
      'app_version',
      'exported_at',
      'asset_count',
      'assets',
    ]) {
      final broken = manifest()..remove(field);
      expect(
        () => BackupManifest.fromJson(broken),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains(field),
          ),
        ),
        reason: '缺少 $field 时说明是哪个字段缺了',
      );
    }
  });

  test('附件清单的键或值不是字符串时拒绝整份清单', () {
    for (final assets in <Map<Object?, Object?>>[
      {'assets/ab/${'a' * 64}': 1},
      {1: 'a' * 64},
    ]) {
      expect(
        () => BackupManifest.fromJson({
          ...manifest(),
          'asset_count': 1,
          'assets': assets,
        }),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'manifest.assets 格式不对',
          ),
        ),
      );
    }
  });

  test('asset_count 与附件清单数量不一致时拒绝', () {
    expect(
      () => BackupManifest.fromJson({...manifest(), 'asset_count': 2}),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'asset_count 与 assets 数量不一致',
        ),
      ),
    );
  });

  test('parse 读到不是对象的 JSON 时给出可读的格式错误', () {
    expect(
      () => BackupManifest.parse(utf8.encode('[1,2,3]')),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'manifest.json 不是对象',
        ),
      ),
    );
    final parsed = BackupManifest.parse(utf8.encode(jsonEncode(manifest())));
    expect(parsed.schemaVersion, 43);
    expect(parsed.appVersion, 'test');
    expect(parsed.assetCount, 1);
    expect(parsed.assets.keys, ['assets/ab/${'a' * 64}']);
    expect(parsed.referenceReport.isEmpty, isTrue);
  });
}

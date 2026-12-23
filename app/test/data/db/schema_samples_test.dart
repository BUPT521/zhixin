import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/schema.dart';
import 'package:zhixin/domain/rules/attachments.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

import '../../../tool/build_schema_samples.dart';

void main() {
  test('仓库里的当前结构样本与生成脚本一致', () async {
    final problems = await checkSchemaSamples();
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('当前结构样本与 drift 建出的结构一致，数据包能通过恢复预检', () async {
    final db = sqlite.sqlite3.open(
      _samplePath('db'),
      mode: sqlite.OpenMode.readOnly,
    );
    addTearDown(db.close);
    _expectCurrentSchema(db);
    for (final entry in requiredColumns.entries) {
      final columns = db
          .select('PRAGMA table_info("${entry.key}")')
          .map((row) => row['name'] as String)
          .toList();
      expect(
        columns,
        entry.value,
        reason: '样本表 ${entry.key} 的列与当前结构不一致，请重新生成样本',
      );
    }

    final dir = await Directory.systemTemp.createTemp('zhixin_schema_sample_');
    addTearDown(() => dir.delete(recursive: true));
    final service = DataPackageService(
      filesDir: dir.path,
      dbPath: p.join(dir.path, 'zhixin.db'),
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    final inspection = await service.inspectPackageFile(
      _samplePath('zhixin.zip'),
    );
    addTearDown(inspection.dispose);
    expect(inspection.schemaVersion, zhixinSchemaVersion);
    expect(inspection.assets.keys.single, assetZipPath(sampleImageHash));
    expect(inspection.assets, hasLength(1));
    expect(inspection.expectedRows['question'], greaterThan(0));
  });

  test('样本清单与当前格式一致', () {
    final archive = ZipDecoder().decodeBytes(
      File(_samplePath('zhixin.zip')).readAsBytesSync(),
    );
    final file = archive.findFile('manifest.json')!;
    final manifest =
        jsonDecode(utf8.decode(file.readBytes()!)) as Map<String, Object?>;
    expect(manifest['format_version'], 1);
    expect(manifest['schema_version'], zhixinSchemaVersion);
    expect(manifest['reference_report'], isA<Map>());
    expect(manifest['asset_count'], 1);
    expect(manifest['assets'], {
      assetZipPath(sampleImageHash): sampleImageHash,
    });
  });
}

String _samplePath(String extension) =>
    p.join(samplesDirectory, 'zhixin_$zhixinSchemaVersion.$extension');

Set<String> _tableNames(sqlite.Database db) => {
  for (final row in db.select(
    "SELECT name FROM sqlite_master WHERE type = 'table' "
    "AND name NOT LIKE 'sqlite_%'",
  ))
    row['name'] as String,
};

Set<String> _indexNames(sqlite.Database db) => {
  for (final row in db.select(
    "SELECT name FROM sqlite_master WHERE type = 'index' "
    "AND name NOT LIKE 'sqlite_%'",
  ))
    row['name'] as String,
};

/// 核对样本结构、完整性与外键。
void _expectCurrentSchema(sqlite.Database db) {
  expect(
    db.select('PRAGMA user_version').single.values.first,
    zhixinSchemaVersion,
  );
  expect(db.select('PRAGMA integrity_check').single.values.first, 'ok');
  expect(db.select('PRAGMA foreign_key_check'), isEmpty);
  expect(_tableNames(db), schemaTableNames());
  expect(_indexNames(db), schemaIndexNames());
  final foreignKeys = <String>{};
  for (final table in schemaTableNames()) {
    for (final row in db.select('PRAGMA foreign_key_list("$table")')) {
      foreignKeys.add('$table.${row['from']}->${row['table']}.${row['to']}');
    }
  }
  expect(foreignKeys, {
    'material_page.material_id->material.id',
    'attempt.question_id->question.id',
    'conversation.attempt_id->attempt.id',
    'message.conversation_id->conversation.id',
  });
  final triggers = db.select(
    "SELECT name FROM sqlite_master WHERE type = 'trigger' "
    "OR type = 'view'",
  );
  expect(triggers, isEmpty, reason: '样本库不应含有触发器或视图');
}

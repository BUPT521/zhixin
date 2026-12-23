/// 当前结构样本库与 `.zhixin.zip` 的生成脚本。
///
/// 用法（在 `app/` 下执行）：
///
/// ```bash
/// dart run tool/build_schema_samples.dart           # 重新生成 test/data/samples
/// dart run tool/build_schema_samples.dart --check   # 与仓库里的样本逐项核对
/// ```
///
/// 样本只保留当前结构，直接用 drift 的 [AppDatabase] 建库。
///
/// 样本是合成数据：虚构的标签、讲义与作答，不含真实学习记录、个人信息与
/// API key。导出时间、行序与压缩包内各条目的修改时间都是固定值，重复运行得到
/// 同样的逻辑内容；SQLite 文件头里记录的库版本号随平台自带的 SQLite 版本变化，
/// 因此 [checkSchemaSamples] 按表、行、索引与清单逐项比较，不比较文件字节。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'package:zhixin/data/backup/backup_manifest.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/sqlite_settings.dart';
import 'package:zhixin/domain/rules/attachments.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

/// 样本目录（相对 `app/`）。
const String samplesDirectory = 'test/data/samples';

/// 样本里的导出时间与压缩包条目的修改时间；固定值让生成结果可重复。
const String sampleExportedAt = '2026-12-21T12:00:00.000Z';

/// 合成附件（1×1 透明 PNG）。
const String sampleImageBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEh'
    'QGAhKmMIQAAAABJRU5ErkJggg==';

/// 样本时间线的固定时刻，按先后顺序排列。
const String sampleTime0 = '2026-12-15T09:00:00.000Z';
const String sampleTime1 = '2026-12-15T09:05:00.000Z';
const String sampleTime2 = '2026-12-15T09:10:00.000Z';
const String sampleTime3 = '2026-12-15T09:30:00.000Z';

/// 样本里用到的附件字节与哈希。
final Uint8List sampleImageBytes = base64Decode(sampleImageBase64);
final String sampleImageHash = sha256.convert(sampleImageBytes).toString();

/// 样本主键：由版本号与业务名字算出，生成与用例读到同一批 id。
String sampleId(String name) =>
    uuidV5('schema_sample/$zhixinSchemaVersion/$name');

/// 生成当前样本（样本库与 `.zhixin.zip`），默认写到 [directory]。
///
/// 返回写出的文件路径；目录不存在时创建。
Future<List<String>> generateSchemaSamples({
  String directory = samplesDirectory,
}) async {
  final target = Directory(directory);
  await target.create(recursive: true);
  final work = await Directory.systemTemp.createTemp('zhixin_sample_build_');
  final written = <String>[];
  try {
    final artifacts = await _buildSample(work);
    final dbFile = File(p.join(target.path, _sampleFileName('db')));
    final zipFile = File(p.join(target.path, _sampleFileName('zhixin.zip')));
    await dbFile.writeAsBytes(artifacts.database, flush: true);
    await zipFile.writeAsBytes(artifacts.package, flush: true);
    written.addAll([dbFile.path, zipFile.path]);
  } finally {
    await work.delete(recursive: true);
  }
  return written;
}

/// 核对仓库里的样本与脚本生成结果一致；返回不一致的条目，空表示一致。
///
/// 样本由 drift 建库，文件字节会随平台 SQLite
/// 版本与页布局变化，因此只比较逻辑内容：库版本号、表、索引、每张表的行，
/// 压缩包里的清单、附件与包内样本库。
Future<List<String>> checkSchemaSamples({
  String directory = samplesDirectory,
}) async {
  final problems = <String>[];
  final work = await Directory.systemTemp.createTemp('zhixin_sample_check_');
  try {
    await generateSchemaSamples(directory: work.path);
    final committedDb = p.join(directory, _sampleFileName('db'));
    final freshDb = p.join(work.path, _sampleFileName('db'));
    if (!await File(committedDb).exists()) {
      problems.add('缺少样本库 test/data/samples/${p.basename(committedDb)}');
      return problems;
    }
    final committed = _databaseDump(committedDb);
    final fresh = _databaseDump(freshDb);
    if (!_sameJson(committed, fresh)) {
      problems.add(
        '样本库 ${p.basename(committedDb)} 与脚本生成结果不一致，'
        '请用 dart run tool/build_schema_samples.dart 重新生成',
      );
    }
    final committedZip = p.join(directory, _sampleFileName('zhixin.zip'));
    final freshZip = p.join(work.path, _sampleFileName('zhixin.zip'));
    if (!await File(committedZip).exists()) {
      problems.add('缺少数据包 test/data/samples/${p.basename(committedZip)}');
      return problems;
    }
    final zipProblems = _comparePackages(
      committedZip,
      freshZip,
      p.basename(committedZip),
      work.path,
    );
    problems.addAll(zipProblems);
  } finally {
    await work.delete(recursive: true);
  }
  return problems;
}

/// 读一份样本库的逻辑结构：库版本、表与索引的建表语句、每张表的行。
Map<String, Object?> _databaseDump(String path) {
  final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
  try {
    final master = [
      for (final row in db.select(
        "SELECT type, name, tbl_name, sql FROM sqlite_master "
        "WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name",
      ))
        {
          'type': row['type'],
          'name': row['name'],
          'tbl_name': row['tbl_name'],
          'sql': row['sql'],
        },
    ];
    final rows = <String, List<Map<String, Object?>>>{};
    final tables = [
      for (final row in master)
        if (row['type'] == 'table') row['name']! as String,
    ]..sort();
    for (final table in tables) {
      final names = db
          .select('PRAGMA table_info("$table")')
          .map((row) => row['name'] as String)
          .toList();
      rows[table] = [
        for (final row in db.select('SELECT * FROM "$table" ORDER BY rowid'))
          {for (final name in names) name: _jsonValue(row[name])},
      ];
    }
    return {
      'user_version': db.select('PRAGMA user_version').first.values.first,
      'master': master,
      'rows': rows,
    };
  } finally {
    db.close();
  }
}

/// 把 BLOB 转成 base64 文本，让逻辑比较能做 JSON 序列化。
Object? _jsonValue(Object? value) {
  if (value is Uint8List) return base64Encode(value);
  if (value is List<int>) return base64Encode(value);
  return value;
}

bool _sameJson(Object? left, Object? right) =>
    jsonEncode(left) == jsonEncode(right);

bool _bytesEqual(Object? left, Object? right) {
  final a = left as List<int>;
  final b = right as List<int>;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

List<String> _comparePackages(
  String committedPath,
  String freshPath,
  String label,
  String workDir,
) {
  final problems = <String>[];
  final committed = _packageContents(committedPath);
  final fresh = _packageContents(freshPath);
  final committedNames = committed.keys.toList()..sort();
  final freshNames = fresh.keys.toList()..sort();
  if (!_sameJson(committedNames, freshNames)) {
    problems.add('数据包 $label 的条目与脚本生成结果不一致');
    return problems;
  }
  for (final name in committedNames) {
    if (name == 'zhixin.db') continue;
    if (!_bytesEqual(committed[name], fresh[name])) {
      problems.add('数据包 $label 的条目 $name 与脚本生成结果不一致');
    }
  }
  final committedDb = File(
    p.join(workDir, 'committed-${p.basename(committedPath)}.db'),
  )..writeAsBytesSync(committed['zhixin.db']! as List<int>);
  final freshDb = p.join(workDir, 'fresh-${p.basename(freshPath)}.db');
  File(freshDb).writeAsBytesSync(fresh['zhixin.db']! as List<int>);
  try {
    if (!_sameJson(_databaseDump(committedDb.path), _databaseDump(freshDb))) {
      problems.add('数据包 $label 里的样本库与脚本生成结果不一致');
    }
  } finally {
    committedDb.deleteSync();
  }
  return problems;
}

/// 按条目名读出压缩包内容；数据库条目按字节保留，其余条目（清单与附件）逐字比较。
Map<String, Object?> _packageContents(String path) {
  final archive = ZipDecoder().decodeBytes(File(path).readAsBytesSync());
  final contents = <String, Object?>{};
  for (final file in archive.files) {
    if (file.isDirectory) continue;
    contents[file.name] = file.readBytes();
  }
  return contents;
}

String _sampleFileName(String extension) =>
    'zhixin_$zhixinSchemaVersion.$extension';

class _SampleArtifacts {
  const _SampleArtifacts({required this.database, required this.package});

  final Uint8List database;
  final Uint8List package;
}

Future<_SampleArtifacts> _buildSample(Directory work) async {
  final dbPath = p.join(work.path, 'zhixin.db');
  await _createDatabase(dbPath);
  final database = await File(dbPath).readAsBytes();
  final package = _encodePackage(database);
  return _SampleArtifacts(database: database, package: package);
}

Uint8List _encodePackage(Uint8List database) {
  final archive = Archive();
  void addBytes(String name, List<int> bytes) {
    final entry = ArchiveFile.bytes(name, bytes)
      ..lastModTime = _sampleZipEpochSeconds;
    archive.addFile(entry);
  }

  final path = assetZipPath(sampleImageHash);
  final manifest = BackupManifest(
    schemaVersion: zhixinSchemaVersion,
    appVersion: '1.0.0-dev.$zhixinSchemaVersion',
    exportedAt: sampleExportedAt,
    assetCount: 1,
    assets: {path: sampleImageHash},
  );
  addBytes('manifest.json', utf8.encode(jsonEncode(manifest.toJson())));
  addBytes('zhixin.db', database);
  addBytes(path, sampleImageBytes);
  return ZipEncoder().encodeBytes(archive);
}

/// 压缩包条目与导出的固定修改时间；同一批输入生成同样的压缩包字节。
final int _sampleZipEpochSeconds =
    DateTime.utc(2026, 12, 21, 12).millisecondsSinceEpoch ~/ 1000;

Future<void> _createDatabase(String path) async {
  final app = AppDatabase(
    NativeDatabase(File(path), setup: configureZhixinSqliteDatabase),
    clock: () => DateTime.parse(sampleTime0),
  );
  try {
    for (final query in _sampleRows()) {
      await app.customStatement(query.sql, query.arguments);
    }
    await app.customStatement(
      "DELETE FROM app_meta WHERE key GLOB 'sync_*' OR key GLOB 'hlc_*'",
    );
    final version = await app.customSelect('PRAGMA user_version').getSingle();
    if (version.data['user_version'] != zhixinSchemaVersion) {
      throw StateError('drift 建出的库版本不是 $zhixinSchemaVersion：${version.data}');
    }
    final integrity = await app
        .customSelect('PRAGMA integrity_check')
        .getSingle();
    if (integrity.data.values.first != 'ok') {
      throw StateError('样本库完整性检查未通过：${integrity.data}');
    }
  } finally {
    await app.close();
  }
  // 样本是导出的备份快照：合掉 WAL 并回到回滚日志模式，样本库与压缩包里的
  // `zhixin.db` 都是单个文件，打开时不会再在样本目录里留下 -wal 与 -shm。
  final db = sqlite.sqlite3.open(path);
  try {
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    db.execute('PRAGMA journal_mode = DELETE');
    db.execute('VACUUM');
  } finally {
    db.close();
  }
}

List<({String sql, List<Object?> arguments})> _sampleRows() {
  const t0 = sampleTime0, t1 = sampleTime1, t2 = sampleTime2;
  const t3 = sampleTime3;
  final tagMain = sampleId('tag/main');
  final tagTopic = sampleId('tag/topic');
  final materialMain = sampleId('material/main');
  final page1 = materialPageId(materialMain, 1);
  final question = sampleId('question/1');
  final attempt = sampleId('attempt/1');
  final conversation = sampleId('conversation/1');
  final attemptThread = sampleId('conversation/2');
  final messageStem = sampleId('message/1');
  final messageHint = sampleId('message/2');
  final messageExplain = sampleId('message/3');
  final planItem = sampleId('plan_item/1');
  final memory = sampleId('memory/1');
  final memoryExtrema = sampleId('memory/2');
  String linkId(String kind, String source, String from, String target) =>
      uuidV5('link|$kind|$source|$from|$target');

  return [
    (
      sql:
          'INSERT INTO tag (id, name, target_date, is_pinned, created_at, '
          'updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [tagMain, '高等数学', '2027-01-10', 1, t0, t0, null],
    ),
    (
      sql:
          'INSERT INTO tag (id, name, target_date, is_pinned, created_at, '
          'updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [tagTopic, '条件概率', null, 0, t0, t0, null],
    ),
    (
      sql:
          'INSERT INTO setting (id, key, value_json, created_at, updated_at, '
          'deleted_at) VALUES (?, ?, ?, ?, ?, ?)',
      arguments: [
        sampleId('setting/persona'),
        'persona.item.sample',
        jsonEncode({'name': '示例人格', 'tone': '简洁'}),
        t0,
        t0,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO material (id, title, source_kind, source_file_name, '
          'source_file_hash, last_read_page, outline_json, created_at, '
          'updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        materialMain,
        '概率论讲义',
        'text',
        null,
        null,
        1,
        null,
        t0,
        t1,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO material_page (id, material_id, page_no, label, content, '
          'image_hashes_json, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        page1,
        materialMain,
        1,
        '',
        '条件概率：P(A|B) = P(AB) / P(B)。',
        '[]',
        t0,
        t1,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO question (id, stem, image_hashes_json, '
          'reference_solution, mastery, interval_days, next_review_at, '
          'created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        question,
        '设 P(AB)=0.3，P(B)=0.6，求 P(A|B)。',
        jsonEncode([sampleImageHash]),
        'P(A|B) = 0.5',
        'basic',
        3,
        t3,
        t0,
        t2,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO attempt (id, question_id, answer_text, image_hashes_json, '
          'approach, is_correct, used_hint, feedback, grading_json, '
          'submitted_at, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        attempt,
        question,
        '0.5',
        '[]',
        '直接用条件概率公式',
        0,
        1,
        '结果对，过程里没写分母',
        jsonEncode({'result': 'partial', 'basis': '结果正确，缺少代入步骤'}),
        t2,
        t1,
        t2,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO conversation (id, attempt_id, title, created_at, '
          'updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?)',
      arguments: [conversation, null, '条件概率的讨论', t0, t2, null],
    ),
    (
      sql:
          'INSERT INTO conversation (id, attempt_id, title, created_at, '
          'updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?)',
      arguments: [attemptThread, attempt, '', t0, t2, null],
    ),
    (
      sql:
          'INSERT INTO message (id, conversation_id, role, help_kind, content, '
          'image_hashes_json, structured_json, created_at, updated_at, '
          'deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        messageStem,
        conversation,
        'user',
        null,
        '设 P(AB)=0.3，P(B)=0.6，求 P(A|B)。',
        jsonEncode([sampleImageHash]),
        null,
        t0,
        t0,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO message (id, conversation_id, role, help_kind, content, '
          'image_hashes_json, structured_json, created_at, updated_at, '
          'deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        messageHint,
        conversation,
        'assistant',
        'hint',
        '先写出 P(A|B) 的定义，再代入已知值。',
        '[]',
        jsonEncode({
          'help_kind': 'hint',
          'citations': [
            {
              'ref': 'material_page/$page1',
              'quote': '条件概率：P(A|B) = P(AB) / P(B)。',
              'verified': true,
            },
          ],
        }),
        t1,
        t1,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO message (id, conversation_id, role, help_kind, content, '
          'image_hashes_json, structured_json, created_at, updated_at, '
          'deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        messageExplain,
        attemptThread,
        'assistant',
        'explain',
        '这道题考的是条件概率公式，先把分母写清楚。',
        '[]',
        null,
        t2,
        t2,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO plan_item (id, title, status, start_at, created_at, '
          'updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [planItem, '再练一道条件概率', 'todo', t3, t1, t1, null],
    ),
    (
      sql:
          'INSERT INTO memory (id, content, is_pinned, valid_until, created_at, '
          'updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [memory, '条件概率题先写公式再代入。', 1, null, t0, t2, null],
    ),
    (
      sql:
          'INSERT INTO memory (id, content, is_pinned, valid_until, created_at, '
          'updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [memoryExtrema, '求最值先找驻点，再比较端点。', 0, null, t0, t1, null],
    ),
    // 关联：标签归属、来源、关于与记忆出处。
    (
      sql:
          'INSERT INTO link (id, kind, source_table, source_id, target_table, '
          'target_id, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        linkId('tag', 'question', question, tagMain),
        'tag',
        'question',
        question,
        'tag',
        tagMain,
        t0,
        t0,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO link (id, kind, source_table, source_id, target_table, '
          'target_id, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        linkId('tag', 'question', question, tagTopic),
        'tag',
        'question',
        question,
        'tag',
        tagTopic,
        t0,
        t0,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO link (id, kind, source_table, source_id, target_table, '
          'target_id, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        linkId('tag', 'material', materialMain, tagMain),
        'tag',
        'material',
        materialMain,
        'tag',
        tagMain,
        t0,
        t0,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO link (id, kind, source_table, source_id, target_table, '
          'target_id, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        linkId('about', 'conversation', conversation, materialMain),
        'about',
        'conversation',
        conversation,
        'material',
        materialMain,
        t0,
        t0,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO link (id, kind, source_table, source_id, target_table, '
          'target_id, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        linkId('about', 'question', question, page1),
        'about',
        'question',
        question,
        'material_page',
        page1,
        t0,
        t0,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO link (id, kind, source_table, source_id, target_table, '
          'target_id, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        linkId('about', 'plan_item', planItem, question),
        'about',
        'plan_item',
        planItem,
        'question',
        question,
        t0,
        t0,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO link (id, kind, source_table, source_id, target_table, '
          'target_id, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        linkId('origin', 'memory', memory, messageHint),
        'origin',
        'memory',
        memory,
        'message',
        messageHint,
        t0,
        t0,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO link (id, kind, source_table, source_id, target_table, '
          'target_id, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        linkId('origin', 'question', question, messageStem),
        'origin',
        'question',
        question,
        'message',
        messageStem,
        t0,
        t0,
        null,
      ],
    ),
  ];
}

Future<void> main(List<String> arguments) async {
  final check = arguments.contains('--check');
  if (check) {
    final problems = await checkSchemaSamples();
    if (problems.isEmpty) {
      stdout.writeln('样本与脚本一致。');
      return;
    }
    for (final problem in problems) {
      stderr.writeln(problem);
    }
    exitCode = 1;
    return;
  }
  await generateSchemaSamples();
  stdout.writeln(
    '已生成 zhixin_$zhixinSchemaVersion '
    '的样本库与 .zhixin.zip：$samplesDirectory',
  );
}

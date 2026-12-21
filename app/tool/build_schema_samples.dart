/// 结构版本样本库与 `.zhixin.zip` 的生成脚本（清单第 7 节第 7 条）。
///
/// 用法（在 `app/` 下执行）：
///
/// ```bash
/// dart run tool/build_schema_samples.dart           # 重新生成 test/data/samples
/// dart run tool/build_schema_samples.dart --check   # 与仓库里的样本逐项核对
/// ```
///
/// 每个已发布的结构版本留一份样本库与一份 `.zhixin.zip`：
///
/// - `zhixin_35.*`：0.5.0 正式版的结构（schema 35），用 `schema_35.sql` 建库；
/// - `zhixin_42.*`：1.0.0 冻结前的开发版结构（schema 42），用 `schema_42.sql` 建库；
/// - `zhixin_43.*`：当前结构（schema 43），直接用 drift 的 [AppDatabase] 建库，
///   建表语句不另抄一份，升级改表时样本随之重新生成。
///
/// 样本是合成数据：虚构的学习目标、讲义与作答，不含真实学习记录、个人信息与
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

import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/sqlite_settings.dart';
import 'package:zhixin/domain/rules/attachments.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

/// 样本目录（相对 `app/`）。
const String samplesDirectory = 'test/data/samples';

/// 样本里的导出时间与压缩包条目的修改时间；固定值让生成结果可重复。
const String sampleExportedAt = '2026-12-21T12:00:00.000Z';

/// 样本覆盖的结构版本。
const List<int> sampleSchemaVersions = [35, 42, 43];

/// 合成附件（1×1 透明 PNG），供 42、43 样本引用。
const String sampleImageBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEh'
    'QGAhKmMIQAAAABJRU5ErkJggg==';

/// 样本时间线的固定时刻，按先后顺序排列。
const String sampleTime0 = '2026-12-15T09:00:00.000Z';
const String sampleTime1 = '2026-12-15T09:05:00.000Z';
const String sampleTime2 = '2026-12-15T09:10:00.000Z';
const String sampleTime3 = '2026-12-15T09:30:00.000Z';
const String sampleTime4 = '2026-12-18T10:00:00.000Z';

/// 样本里用到的附件字节与哈希。
final Uint8List sampleImageBytes = base64Decode(sampleImageBase64);
final String sampleImageHash = sha256.convert(sampleImageBytes).toString();

/// 样本主键：由版本号与业务名字算出，生成与用例读到同一批 id。
String sampleId(int schemaVersion, String name) =>
    uuidV5('schema_sample/$schemaVersion/$name');

/// 生成三份样本（样本库与 `.zhixin.zip`），默认写到 [directory]。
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
    for (final version in sampleSchemaVersions) {
      final artifacts = await _buildSample(version, work);
      final dbFile = File(p.join(target.path, _sampleFileName(version, 'db')));
      final zipFile = File(
        p.join(target.path, _sampleFileName(version, 'zhixin.zip')),
      );
      await dbFile.writeAsBytes(artifacts.database, flush: true);
      await zipFile.writeAsBytes(artifacts.package, flush: true);
      written.addAll([dbFile.path, zipFile.path]);
    }
  } finally {
    await work.delete(recursive: true);
  }
  return written;
}

/// 核对仓库里的样本与脚本生成结果一致；返回不一致的条目，空表示一致。
///
/// 旧样本库用回滚日志格式、新样本由 drift 建库，两边的文件字节会随平台 SQLite
/// 版本与页布局变化，因此只比较逻辑内容：库版本号、表、索引、每张表的行，
/// 压缩包里的清单、附件与包内样本库。
Future<List<String>> checkSchemaSamples({
  String directory = samplesDirectory,
}) async {
  final problems = <String>[];
  final work = await Directory.systemTemp.createTemp('zhixin_sample_check_');
  try {
    await generateSchemaSamples(directory: work.path);
    for (final version in sampleSchemaVersions) {
      final committedDb = p.join(directory, _sampleFileName(version, 'db'));
      final freshDb = p.join(work.path, _sampleFileName(version, 'db'));
      if (!await File(committedDb).exists()) {
        problems.add('缺少样本库 test/data/samples/${p.basename(committedDb)}');
        continue;
      }
      final committed = _databaseDump(committedDb);
      final fresh = _databaseDump(freshDb);
      if (!_sameJson(committed, fresh)) {
        problems.add(
          '样本库 ${p.basename(committedDb)} 与脚本生成结果不一致，'
          '请用 dart run tool/build_schema_samples.dart 重新生成',
        );
      }
      final committedZip = p.join(
        directory,
        _sampleFileName(version, 'zhixin.zip'),
      );
      final freshZip = p.join(
        work.path,
        _sampleFileName(version, 'zhixin.zip'),
      );
      if (!await File(committedZip).exists()) {
        problems.add('缺少数据包 test/data/samples/${p.basename(committedZip)}');
        continue;
      }
      final zipProblems = _comparePackages(
        committedZip,
        freshZip,
        p.basename(committedZip),
        work.path,
      );
      problems.addAll(zipProblems);
    }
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

String _sampleFileName(int schemaVersion, String extension) =>
    'zhixin_$schemaVersion.$extension';

class _SampleArtifacts {
  const _SampleArtifacts({required this.database, required this.package});

  final Uint8List database;
  final Uint8List package;
}

Future<_SampleArtifacts> _buildSample(int schemaVersion, Directory work) async {
  final dbPath = p.join(work.path, 'schema_${schemaVersion}_build.db');
  switch (schemaVersion) {
    case 35:
      _createSchema35Database(dbPath);
    case 42:
      _createSchema42Database(dbPath);
    case 43:
      await _createSchema43Database(dbPath);
    default:
      throw ArgumentError.value(schemaVersion, 'schemaVersion', '没有这个版本的样本');
  }
  final database = await File(dbPath).readAsBytes();
  final package = _encodePackage(
    schemaVersion: schemaVersion,
    database: database,
    assets: schemaVersion == 35
        ? const {}
        : {assetZipPath(sampleImageHash, sharded: true): sampleImageBytes},
  );
  return _SampleArtifacts(database: database, package: package);
}

Uint8List _encodePackage({
  required int schemaVersion,
  required Uint8List database,
  required Map<String, Uint8List> assets,
}) {
  final archive = Archive();
  void addBytes(String name, List<int> bytes) {
    final entry = ArchiveFile.bytes(name, bytes)
      ..lastModTime = _sampleZipEpochSeconds;
    archive.addFile(entry);
  }

  addBytes(
    'manifest.json',
    utf8.encode(jsonEncode(_manifest(schemaVersion, assets))),
  );
  addBytes('zhixin.db', database);
  for (final entry in assets.entries) {
    addBytes(entry.key, entry.value);
  }
  return ZipEncoder().encodeBytes(archive);
}

/// 压缩包条目与导出的固定修改时间；同一批输入生成同样的压缩包字节。
final int _sampleZipEpochSeconds =
    DateTime.utc(2026, 12, 21, 12).millisecondsSinceEpoch ~/ 1000;

/// 各版本导出清单的形状：0.5.0 的版本库备份、42 的单包导出、43 起的单包导出。
Map<String, Object?> _manifest(
  int schemaVersion,
  Map<String, Uint8List> assets,
) {
  final digests = {for (final name in assets.keys) name: _hashOfZipPath(name)};
  switch (schemaVersion) {
    case 35:
      return {
        'schema_version': 35,
        'app_version': '0.5.0',
        'exported_at': sampleExportedAt,
        // 0.5.0 的版本库备份清单：BackupManifest 的字段之外另有 kind 与 assets。
        'image_count': 0,
        'images': <String, String>{},
        'kind': 'repository',
        'assets': digests,
      };
    case 42:
      return {
        'schema_version': 42,
        'app_version': '0.6.0-dev.42',
        'exported_at': sampleExportedAt,
        'asset_count': digests.length,
        'assets': digests,
      };
    case 43:
      return {
        'format_version': 1,
        'schema_version': 43,
        'app_version': '1.0.0-dev.43',
        'exported_at': sampleExportedAt,
        'asset_count': digests.length,
        'assets': digests,
      };
    default:
      throw ArgumentError.value(schemaVersion, 'schemaVersion', '没有这个版本');
  }
}

/// 压缩包条目路径按哈希换算回文件名：`assets/<前两位>/<哈希>`。
String _hashOfZipPath(String zipPath) => p.basename(zipPath);

// ---------------------------------------------------------------------------
// schema 35（0.5.0）
// ---------------------------------------------------------------------------

void _createSchema35Database(String path) {
  final db = sqlite.sqlite3.open(path);
  try {
    db.execute('PRAGMA auto_vacuum = INCREMENTAL');
    db.execute('PRAGMA foreign_keys = ON');
    for (final statement in _readSchemaStatements('schema_35.sql')) {
      db.execute(statement);
    }
    db.execute('PRAGMA user_version = 35');
    for (final query in _schema35Rows()) {
      db.execute(query.sql, query.arguments);
    }
    db.execute('PRAGMA foreign_keys = OFF');
    db.execute('VACUUM');
  } finally {
    db.close();
  }
}

/// 每一条样本数据的语句与参数；按外键依赖顺序排列。
List<({String sql, List<Object?> arguments})> _schema35Rows() {
  const t0 = sampleTime0, t1 = sampleTime1, t2 = sampleTime2;
  const t3 = sampleTime3, t4 = sampleTime4;
  final goalMain = sampleId(35, 'goal/main');
  final goalLinear = sampleId(35, 'goal/linear');
  final materialMain = sampleId(35, 'material/main');
  final materialDerivative = sampleId(35, 'material/derivative');
  final page1 = sampleId(35, 'page/main/1');
  final page2 = sampleId(35, 'page/main/2');
  final page3 = sampleId(35, 'page/derivative/1');
  final conversationLimit = sampleId(35, 'conversation/limit');
  final conversationDerivative = sampleId(35, 'conversation/derivative');
  final messageStem = sampleId(35, 'message/stem');
  final messageAnswer = sampleId(35, 'message/answer');
  final messageDerivative = sampleId(35, 'message/derivative');
  final studyPlan = sampleId(35, 'study_plan/limit');
  final planItemReview = sampleId(35, 'plan_item/review');
  final planItemDerivative = sampleId(35, 'plan_item/derivative');
  final session = sampleId(35, 'study_session/limit');
  final attemptLimit = sampleId(35, 'attempt/limit');
  final attemptDerivative = sampleId(35, 'attempt/derivative');
  final memoryDefinition = sampleId(35, 'memory/definition');
  final memoryExtrema = sampleId(35, 'memory/extrema');
  final memoryMistake = sampleId(35, 'memory/mistake');

  return [
    // 版本元数据：0.5.0 建库时写入的两个版本键与默认截止小时。
    (
      sql:
          'INSERT INTO app_meta (key, value, updated_at) VALUES (?, ?, ?), '
          ' (?, ?, ?), (?, ?, ?)',
      arguments: [
        'schema_version', '35', t0, //
        'sync_protocol_version', '35', t0, //
        'day_cutoff_hour', '4', t0, //
      ],
    ),
    // 学习目标与教材、讲义。
    (
      sql:
          'INSERT INTO learning_goal (id, title, scope_text, due_date, status, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        goalMain,
        '高等数学 · 期末复习',
        '极限、导数与积分',
        '2027-01-10',
        'active',
        t0,
        t0,
      ],
    ),
    (
      sql:
          'INSERT INTO learning_goal (id, title, scope_text, due_date, status, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [goalLinear, '线性代数 · 行列式', '', null, 'paused', t0, t0],
    ),
    (
      sql:
          'INSERT INTO material (id, title, kind, source_ref, source_file_name, '
          'source_file_hash, goal_id, created_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        materialMain,
        '极限与连续讲义',
        'text',
        '按课堂板书整理',
        null,
        null,
        goalMain,
        t0,
        t1,
      ],
    ),
    (
      sql:
          'INSERT INTO material (id, title, kind, source_ref, source_file_name, '
          'source_file_hash, goal_id, created_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        materialDerivative,
        '导数应用题单',
        'text',
        '第 5 章课后题',
        null,
        null,
        goalLinear,
        t0,
        t1,
      ],
    ),
    (
      sql:
          'INSERT INTO material_page (id, material_id, page_no, label, content, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        page1,
        materialMain,
        1,
        '第 1 页',
        '定义：对任意 ε>0，存在 N，当 n>N 时 |a_n - a| < ε。',
        t0,
        t1,
      ],
    ),
    (
      sql:
          'INSERT INTO material_page (id, material_id, page_no, label, content, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [page2, materialMain, 2, '第 2 页', '常用结论：夹逼定理与单调有界。', t0, t1],
    ),
    (
      sql:
          'INSERT INTO material_page (id, material_id, page_no, label, content, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        page3,
        materialDerivative,
        1,
        null,
        '求 f(x)=x^3-3x 在闭区间上的最大值与最小值。',
        t0,
        t1,
      ],
    ),
    // 讨论与消息。
    (
      sql:
          'INSERT INTO conversation (id, title, goal_id, material_id, page_no, '
          'source_ref, context_text, question_message_id, entry_kind, ended_at, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        conversationLimit,
        'ε-N 定义怎么用',
        goalMain,
        materialMain,
        1,
        null,
        '复习数列极限',
        messageStem,
        'text',
        null,
        t0,
        t2,
      ],
    ),
    (
      sql:
          'INSERT INTO conversation (id, title, goal_id, material_id, page_no, '
          'source_ref, context_text, question_message_id, entry_kind, ended_at, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        conversationDerivative,
        '导数求最值',
        goalLinear,
        materialDerivative,
        1,
        null,
        null,
        messageDerivative,
        'text',
        null,
        t0,
        t2,
      ],
    ),
    (
      sql:
          'INSERT INTO message (id, conversation_id, role, content, '
          'image_hashes_json, structured_json, created_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        messageStem,
        conversationLimit,
        'user',
        '证明 lim(n→∞)(2n+1)/(n+3) = 2。',
        null,
        null,
        t0,
      ],
    ),
    (
      sql:
          'INSERT INTO message (id, conversation_id, role, content, '
          'image_hashes_json, structured_json, created_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        messageAnswer,
        conversationLimit,
        'assistant',
        '把 |a_n-2| 化成 5/(n+3)，再解不等式 5/(n+3) < ε。',
        null,
        null,
        t1,
      ],
    ),
    (
      sql:
          'INSERT INTO message (id, conversation_id, role, content, '
          'image_hashes_json, structured_json, created_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        messageDerivative,
        conversationDerivative,
        'user',
        '求 f(x)=x^3-3x 在 [-2,2] 上的最值。',
        null,
        null,
        t0,
      ],
    ),
    // 系统学习计划、待办与学习场次。
    (
      sql:
          'INSERT INTO study_plan (id, material_id, goal_id, conversation_id, '
          'title, page_from, page_to, status, created_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        studyPlan,
        materialMain,
        goalMain,
        null,
        '极限专题复习',
        1,
        2,
        'active',
        t0,
        t1,
      ],
    ),
    (
      sql:
          'INSERT INTO plan_item (id, goal_id, conversation_id, study_plan_id, '
          'seq, title, note, page_from, page_to, due_at, est_minutes, priority, '
          'status, source, origin_json, completed_at, created_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        planItemReview,
        goalMain,
        null,
        studyPlan,
        1,
        '复习 ε-N 定义',
        '先看定义再看例题',
        1,
        2,
        t3,
        30,
        1,
        'done',
        'user',
        null,
        t3,
        t0,
        t3,
      ],
    ),
    (
      sql:
          'INSERT INTO plan_item (id, goal_id, conversation_id, study_plan_id, '
          'seq, title, note, page_from, page_to, due_at, est_minutes, priority, '
          'status, source, origin_json, completed_at, created_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        planItemDerivative,
        goalLinear,
        conversationDerivative,
        null,
        null,
        '完成导数应用题单',
        null,
        1,
        1,
        t3,
        20,
        0,
        'todo',
        'ai',
        null,
        null,
        t0,
        t1,
      ],
    ),
    (
      sql:
          'INSERT INTO study_session (id, goal_id, plan_item_id, conversation_id, '
          'summary, outcome, started_at, ended_at, created_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        session,
        goalMain,
        planItemReview,
        conversationLimit,
        '专注 25 分钟，整理 ε-N 定义',
        'done',
        t0,
        t2,
        t0,
        t2,
      ],
    ),
    (
      sql:
          'INSERT INTO attempt (id, conversation_id, session_id, '
          'redo_of_attempt_id, user_answer, solution, is_correct, independent, '
          'delayed, help_json, feedback, submitted_at, created_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        attemptLimit,
        conversationLimit,
        session,
        null,
        '取 N = 5/ε，当 n>N 时 |a_n-2| < ε。',
        '先通分化简，再解不等式',
        0,
        1,
        0,
        jsonEncode([
          {
            'content': '先判断是不是未定式，再决定用定义还是夹逼。',
            'at': t1,
            'kind': 'hint',
            'from_model': false,
          },
        ]),
        null,
        t2,
        t1,
        t2,
      ],
    ),
    (
      sql:
          'INSERT INTO attempt (id, conversation_id, session_id, '
          'redo_of_attempt_id, user_answer, solution, is_correct, independent, '
          'delayed, help_json, feedback, submitted_at, created_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        attemptDerivative,
        conversationDerivative,
        null,
        null,
        '最大值为 2，最小值为 -2。',
        '求导找驻点 x=±1，再比较端点。',
        1,
        1,
        0,
        null,
        '结论正确',
        t2,
        t1,
        t2,
      ],
    ),
    // 模型与用户判断：0.5.0 存在独立 assessment 表，投影时合成批改结论。
    (
      sql:
          'INSERT INTO assessment (id, attempt_id, kind, result, basis, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        sampleId(35, 'assessment/limit/model'),
        attemptLimit,
        'model',
        'partial',
        '思路对，解不等式时把 ε 的范围写反了',
        t2,
        t2,
      ],
    ),
    (
      sql:
          'INSERT INTO assessment (id, attempt_id, kind, result, basis, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        sampleId(35, 'assessment/limit/user'),
        attemptLimit,
        'user',
        'wrong',
        null,
        t2,
        t2,
      ],
    ),
    (
      sql:
          'INSERT INTO assessment (id, attempt_id, kind, result, basis, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        sampleId(35, 'assessment/derivative/model'),
        attemptDerivative,
        'model',
        'correct',
        '最大值与最小值都对',
        t2,
        t2,
      ],
    ),
    // 记忆、使用统计与召回缓冲。
    (
      sql:
          'INSERT INTO memory (id, kind, content, scope, source_kind, source_id, '
          'valid_until, search_terms, reviewed_at, status, created_at, '
          'updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        memoryDefinition,
        'semantic',
        '做极限题先判断未定式类型：直接代入、等价无穷小或夹逼。',
        null,
        'user',
        null,
        null,
        '',
        null,
        'active',
        t0,
        t1,
      ],
    ),
    (
      sql:
          'INSERT INTO memory (id, kind, content, scope, source_kind, source_id, '
          'valid_until, search_terms, reviewed_at, status, created_at, '
          'updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        memoryExtrema,
        'procedural',
        '求闭区间最值：比较驻点、端点和不可导点。',
        'goal:$goalLinear',
        'user',
        null,
        null,
        '',
        null,
        'active',
        t0,
        t1,
      ],
    ),
    (
      sql:
          'INSERT INTO memory (id, kind, content, scope, source_kind, source_id, '
          'valid_until, search_terms, reviewed_at, status, created_at, '
          'updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        memoryMistake,
        'episodic',
        '上次 ε-N 题错在不等式的方向。',
        null,
        'attempt',
        attemptLimit,
        t4,
        '',
        null,
        'active',
        t1,
        t1,
      ],
    ),
    (
      sql:
          'INSERT INTO memory_usage (id, memory_id, device_id, recall_count, '
          'search_count, last_recalled_at, last_searched_at, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        sampleId(35, 'usage/definition'),
        memoryDefinition,
        'sample-device',
        3,
        1,
        t3,
        t2,
        t3,
      ],
    ),
    (
      sql:
          'INSERT INTO local_memory_use (memory_id, kind, used_at) '
          'VALUES (?, ?, ?)',
      arguments: [memoryDefinition, 'recall', t3],
    ),
    // 0.5.0 的版本引擎状态：一条基线提交与它的命名版本。
    (
      sql:
          'INSERT INTO revision_commit (id, parent_id, generation, '
          'state_digest, actor, kind, uid, action, restored_commit_id, '
          'reverted_commit_id, byte_length, created_at, origin_device, '
          'authored_at, server_seq) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        1,
        null,
        1,
        'sha256:sample-baseline',
        'user',
        'baseline',
        'sample-baseline',
        '导入示例数据',
        null,
        null,
        0,
        t0,
        null,
        null,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO revision_state (id, active_commit, capturing, suppress, '
          'next_commit, head_commit_id, table_digests_json) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [1, null, 0, 0, 2, 1, '{}'],
    ),
    (
      sql:
          'INSERT INTO revision_ref (name, commit_uid, sync_state, note, '
          'created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)',
      arguments: ['初始', 'sample-baseline', 'clean', null, t0, t0],
    ),
  ];
}

// ---------------------------------------------------------------------------
// schema 42（开发版）
// ---------------------------------------------------------------------------

void _createSchema42Database(String path) {
  final db = sqlite.sqlite3.open(path);
  try {
    db.execute('PRAGMA auto_vacuum = INCREMENTAL');
    db.execute('PRAGMA foreign_keys = ON');
    for (final statement in _readSchemaStatements('schema_42.sql')) {
      db.execute(statement);
    }
    db.execute('PRAGMA user_version = 42');
    for (final query in _schema42Rows()) {
      db.execute(query.sql, query.arguments);
    }
    db.execute('PRAGMA foreign_keys = OFF');
    db.execute('VACUUM');
  } finally {
    db.close();
  }
}

List<({String sql, List<Object?> arguments})> _schema42Rows() {
  const t0 = sampleTime0, t1 = sampleTime1, t2 = sampleTime2;
  const t3 = sampleTime3, t4 = sampleTime4;
  final goalMain = sampleId(42, 'goal/main');
  final materialMain = sampleId(42, 'material/main');
  final page1 = sampleId(42, 'material_page/1');
  final question = sampleId(42, 'question/1');
  final attempt = sampleId(42, 'attempt/1');
  final conversation = sampleId(42, 'conversation/1');
  final attemptThread = sampleId(42, 'conversation/2');
  final messageStem = sampleId(42, 'message/1');
  final messageHint = sampleId(42, 'message/2');
  final messageExplain = sampleId(42, 'message/3');
  final planItem = sampleId(42, 'plan_item/1');
  final memory = sampleId(42, 'memory/1');
  final memoryExtrema = sampleId(42, 'memory/2');

  return [
    (
      sql:
          'INSERT INTO app_meta (key, value, updated_at) VALUES (?, ?, ?), '
          ' (?, ?, ?), (?, ?, ?)',
      arguments: [
        'schema_version', '42', t0, //
        'sync_protocol_version', '2', t0, //
        'day_cutoff_hour', '4', t0, //
      ],
    ),
    (
      sql:
          'INSERT INTO learning_goal (id, title, target_date, created_at, '
          'updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?)',
      arguments: [goalMain, '高等数学 · 期末复习', '2027-01-10', t0, t0, null],
    ),
    (
      sql:
          'INSERT INTO material (id, goal_id, title, source_kind, '
          'source_file_name, source_file_hash, last_read_page, total_pages, '
          'outline_json, parse_status, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        materialMain,
        goalMain,
        '概率论讲义',
        'text',
        null,
        null,
        1,
        1,
        null,
        'ready',
        t0,
        t1,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO material_page (id, material_id, page_no, label, content, '
          'image_hash, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        page1,
        materialMain,
        1,
        '',
        '条件概率：P(A|B) = P(AB) / P(B)。',
        null,
        t0,
        t1,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO question (id, goal_id, material_id, page_no, '
          'origin_link, stem, image_hashes_json, reference_solution, tags, '
          'mastery, interval_days, review_count, next_review_at, created_at, '
          'updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        question,
        goalMain,
        materialMain,
        1,
        'zhixin://conversation/$conversation#$messageStem',
        '设 P(AB)=0.3，P(B)=0.6，求 P(A|B)。',
        jsonEncode([sampleImageHash]),
        'P(A|B) = 0.5',
        jsonEncode(['条件概率', '概率论']),
        'basic',
        3,
        2,
        t3,
        t0,
        t2,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO attempt (id, question_id, source_message_id, answer_text, '
          'solution_note, is_correct, used_hint, feedback, model_result, '
          'model_basis, submitted_at, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        attempt,
        question,
        null,
        '0.5',
        '直接用条件概率公式',
        0,
        1,
        '结果对，过程里没写分母',
        'partial',
        '结果正确，缺少代入步骤',
        t2,
        t1,
        t2,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO conversation (id, goal_id, material_id, attempt_id, '
          'title, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        conversation,
        goalMain,
        materialMain,
        null,
        '条件概率的讨论',
        t0,
        t2,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO conversation (id, goal_id, material_id, attempt_id, '
          'title, created_at, updated_at, deleted_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [attemptThread, null, null, attempt, '', t0, t2, null],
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
          'question_id': question,
          'attempt_id': attempt,
          'citations': [
            {
              'material_id': materialMain,
              'page_no': 1,
              'quote': '条件概率：P(A|B) = P(AB) / P(B)。',
              'verified': true,
            },
          ],
          'used_pages': [
            {'material_id': materialMain, 'page_no': 1},
          ],
          'next_steps': <Object?>[],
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
          'INSERT INTO plan_item (id, question_id, title, status, start_at, '
          'created_at, updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [planItem, question, '再练一道条件概率', 'todo', t3, t1, t1, null],
    ),
    (
      sql:
          'INSERT INTO memory (id, content, is_pinned, valid_until, link, '
          'created_at, updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        memory,
        '条件概率题先写公式再代入。',
        1,
        null,
        'zhixin://message/$messageHint',
        t0,
        t2,
        null,
      ],
    ),
    (
      sql:
          'INSERT INTO memory (id, content, is_pinned, valid_until, link, '
          'created_at, updated_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [memoryExtrema, '求最值先找驻点，再比较端点。', 0, null, null, t0, t1, null],
    ),
    // 回收站里的一条软删材料页之外的记录：这里放一条软删的记忆，检查级联与保留。
    (
      sql:
          'INSERT INTO action_receipt (id, action_kind, summary, '
          'undo_payload_json, conversation_id, reverted_at, created_at, '
          'expires_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        sampleId(42, 'action_receipt/1'),
        'question.create',
        '新建题目',
        jsonEncode({'version': 2, 'changes': <Object?>[]}),
        null,
        null,
        t2,
        t4,
      ],
    ),
  ];
}

// ---------------------------------------------------------------------------
// schema 43（当前结构，建表交给 drift）
// ---------------------------------------------------------------------------

Future<void> _createSchema43Database(String path) async {
  final app = AppDatabase(
    NativeDatabase(File(path), setup: configureZhixinSqliteDatabase),
  );
  try {
    for (final query in _schema43Rows()) {
      await app.customStatement(query.sql, query.arguments);
    }
    final version = await app.customSelect('PRAGMA user_version').getSingle();
    if (version.data['user_version'] != 43) {
      throw StateError('drift 建出的库版本不是 43：${version.data}');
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

List<({String sql, List<Object?> arguments})> _schema43Rows() {
  const t0 = sampleTime0, t1 = sampleTime1, t2 = sampleTime2;
  const t3 = sampleTime3, t4 = sampleTime4;
  final tagMain = sampleId(43, 'tag/main');
  final tagTopic = sampleId(43, 'tag/topic');
  final materialMain = sampleId(43, 'material/main');
  final page1 = uuidV5('material_page|$materialMain|1');
  final question = sampleId(43, 'question/1');
  final attempt = sampleId(43, 'attempt/1');
  final conversation = sampleId(43, 'conversation/1');
  final attemptThread = sampleId(43, 'conversation/2');
  final messageStem = sampleId(43, 'message/1');
  final messageHint = sampleId(43, 'message/2');
  final messageExplain = sampleId(43, 'message/3');
  final planItem = sampleId(43, 'plan_item/1');
  final memory = sampleId(43, 'memory/1');
  final memoryExtrema = sampleId(43, 'memory/2');
  String linkId(String kind, String source, String from, String target) =>
      uuidV5('link|$kind|$source|$from|$target');

  return [
    (
      sql:
          'INSERT INTO app_meta (key, value, updated_at) VALUES (?, ?, ?), '
          ' (?, ?, ?), (?, ?, ?)',
      arguments: [
        'schema_version', '43', t0, //
        'sync_protocol_version', '2', t0, //
        'day_cutoff_hour', '4', t0, //
      ],
    ),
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
        sampleId(43, 'setting/persona'),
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
    (
      sql:
          'INSERT INTO action_receipt (id, action_kind, summary, '
          'undo_payload_json, reverted_at, created_at, expires_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
      arguments: [
        sampleId(43, 'action_receipt/1'),
        'question.create',
        '新建题目',
        jsonEncode({'version': 2, 'changes': <Object?>[]}),
        null,
        t2,
        t4,
      ],
    ),
  ];
}

// ---------------------------------------------------------------------------
// 公共工具
// ---------------------------------------------------------------------------

/// 读建表语句 SQL 文件：去掉整行注释后按分号切开，空语句跳过。
List<String> _readSchemaStatements(String fileName) {
  final path = p.join(samplesDirectory, fileName);
  final text = File(path).readAsStringSync();
  final buffer = StringBuffer();
  for (final line in const LineSplitter().convert(text)) {
    final trimmed = line.trim();
    if (trimmed.startsWith('--')) continue;
    buffer.writeln(line);
  }
  return [
    for (final statement in buffer.toString().split(';'))
      if (statement.trim().isNotEmpty) '${statement.trim()};',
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
    '已生成 ${sampleSchemaVersions.map((v) => 'zhixin_$v').join('、')} '
    '的样本库与 .zhixin.zip：$samplesDirectory',
  );
}

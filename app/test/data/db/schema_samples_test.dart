import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/schema.dart';
import 'package:zhixin/data/db/schema_upgrade.dart';
import 'package:zhixin/domain/rules/attachments.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

import '../../../tool/build_schema_samples.dart';

/// 已发布结构版本的样本库与 `.zhixin.zip`（清单第 7 节第 7 条）。
///
/// 样本存放在 `app/test/data/samples/`，由 `tool/build_schema_samples.dart`
/// 生成；这里核对三件事：
///
/// 1. 仓库里的样本与生成脚本一致（生成脚本改动后要重新生成并随样本提交）；
/// 2. 旧样本库（0.5.0 的 schema 35、开发版的 schema 42）能沿升级链升到 43，
///    升级后的表、索引、外键与关键数据正确；
/// 3. 当前 schema 的样本与 drift 建出的结构一致，且样本 `.zhixin.zip` 能通过
///    当前的恢复预检。
void main() {
  test('仓库里的结构版本样本与生成脚本一致', () async {
    final problems = await checkSchemaSamples();
    expect(problems, isEmpty, reason: problems.join('\n'));
    for (final version in sampleSchemaVersions) {
      for (final extension in ['db', 'zhixin.zip']) {
        expect(
          File(_samplePath(version, extension)).existsSync(),
          isTrue,
          reason: '缺少样本 test/data/samples/zhixin_$version.$extension',
        );
      }
    }
  });

  test('schema 35 样本库升级到 43：表、索引、外键与关键数据', () async {
    final staged = await _stageSample(35);
    addTearDown(() => staged.dir.delete(recursive: true));
    await upgradeClientDatabaseIfNeeded(
      path: staged.dbPath,
      assetsDir: staged.assetsDir,
      inCurrentIsolate: true,
    );

    final db = sqlite.sqlite3.open(staged.dbPath);
    addTearDown(db.close);
    _expectUpgradedSchema(db);

    // 学习目标转换成的常用标签：名称取原目标标题，标为常用。
    final tags = db.select('SELECT id, name, is_pinned FROM tag ORDER BY name');
    expect(tags.map((row) => row['name']), ['线性代数 · 行列式', '高等数学 · 期末复习']);
    expect(tags.map((row) => row['is_pinned']), [1, 1]);

    // 两条讨论各生成一道题：题干取提问消息，作答挂在对应题目上。
    final conversation = sampleId(35, 'conversation/limit');
    final stemMessage = sampleId(35, 'message/stem');
    final question = uuidV5('v37_question:$conversation:$stemMessage');
    final questionRow = db.select('SELECT * FROM question WHERE id = ?', [
      question,
    ]).single;
    expect(questionRow['stem'], '证明 lim(n→∞)(2n+1)/(n+3) = 2。');
    expect(questionRow['mastery'], 'unmastered');
    expect(questionRow['interval_days'], 1);

    // 来源消息、材料页与标题标签都转成 `link`；页主键按材料与页码重算。
    final material = sampleId(35, 'material/main');
    final page = uuidV5('material_page|$material|1');
    final links = {
      for (final row in db.select(
        'SELECT kind, source_table, source_id, target_table, target_id FROM link',
      ))
        '${row['kind']}|${row['source_table']}|${row['source_id']}|'
                '${row['target_table']}|${row['target_id']}':
            true,
    };
    expect(links, contains('origin|question|$question|message|$stemMessage'));
    expect(links, contains('about|question|$question|material_page|$page'));
    expect(
      links,
      contains('about|conversation|$conversation|material|$material'),
    );
    expect(
      db.select(
        'SELECT 1 FROM link WHERE source_table = ? AND source_id = ? '
        'AND kind = ? AND target_table = ?',
        ['memory', sampleId(35, 'memory/mistake'), 'origin', 'attempt'],
      ),
      isNotEmpty,
      reason: '旧记忆的出处要保留成 origin 关联',
    );

    // 0.5.0 的模型判断与用户判断合成批改结论。
    final attempt = db.select('SELECT * FROM attempt WHERE id = ?', [
      sampleId(35, 'attempt/limit'),
    ]).single;
    expect(attempt['question_id'], question);
    expect(attempt['answer_text'], '取 N = 5/ε，当 n>N 时 |a_n-2| < ε。');
    expect(attempt['approach'], '先通分化简，再解不等式');
    expect(attempt['used_hint'], 0);
    expect(jsonDecode(attempt['grading_json']! as String), {
      'result': 'partial',
      'basis': '思路对，解不等式时把 ε 的范围写反了',
    });

    // 旧库的题目作答提示消息随投影补成 assistant 消息。
    final synthesized = db.select('SELECT * FROM message WHERE content = ?', [
      '先判断是不是未定式，再决定用定义还是夹逼。',
    ]);
    expect(synthesized, hasLength(1));
    expect(synthesized.single['role'], 'assistant');
    expect(synthesized.single['help_kind'], 'hint');

    // 学习场次、目标、标签表与版本引擎的旧表都不进新库。
    final tables = _tableNames(db);
    for (final dropped in const [
      'learning_goal',
      'study_plan',
      'study_session',
      'assessment',
      'memory_usage',
      'local_memory_use',
      'revision_commit',
      'revision_state',
      'revision_ref',
      'asset_object',
      'sync_shadow',
    ]) {
      expect(tables, isNot(contains(dropped)), reason: '$dropped 应已删除');
    }
    expect(tables, schemaTableNames());
    expect(_indexNames(db), schemaIndexNames());
  });

  test('schema 42 样本库升级到 43：标签、页主键、图片、批改与消息 JSON', () async {
    final staged = await _stageSample(42);
    addTearDown(() => staged.dir.delete(recursive: true));
    await upgradeClientDatabaseIfNeeded(
      path: staged.dbPath,
      assetsDir: staged.assetsDir,
      inCurrentIsolate: true,
    );
    // 升级会核对旧库引用的附件，包里的附件必须已经落在 assets 根目录下。
    expect(
      File(p.join(staged.assetsDir, assetRelativePath(sampleImageHash)))
          .existsSync(),
      isTrue,
    );

    final db = sqlite.sqlite3.open(staged.dbPath);
    addTearDown(db.close);
    _expectUpgradedSchema(db);

    final goal = sampleId(42, 'goal/main');
    final material = sampleId(42, 'material/main');
    final question = sampleId(42, 'question/1');
    final attempt = sampleId(42, 'attempt/1');
    final page = uuidV5('material_page|$material|1');
    final messageStem = sampleId(42, 'message/1');
    final messageHint = sampleId(42, 'message/2');

    // 目标变成常用标签；题目上的标签名称转成非优先标签并以关联表达。
    final tagNames = db
        .select(
          'SELECT t.name FROM link l JOIN tag t ON t.id = l.target_id '
          "WHERE l.kind = 'tag' AND l.source_table = 'question' "
          'AND l.source_id = ? ORDER BY t.name',
          [question],
        )
        .map((row) => row['name'])
        .toList();
    // 题目自己的标签名称之外，归属的学习目标也以标签关联表达。
    expect(tagNames, ['条件概率', '概率论', '高等数学 · 期末复习']);
    expect(
      db.select('SELECT is_pinned FROM tag WHERE id = ? AND is_pinned = 1', [
        goal,
      ]),
      isNotEmpty,
      reason: '学习目标转换成的标签是常用标签',
    );

    // 材料页主键按材料编号与页码重算，图片列改成数组。
    final pageRow = db.select('SELECT * FROM material_page WHERE id = ?', [
      page,
    ]).single;
    expect(pageRow['content'], '条件概率：P(A|B) = P(AB) / P(B)。');
    expect(pageRow['image_hashes_json'], '[]');
    expect(
      db.select('SELECT 1 FROM material_page WHERE id = ?', [
        sampleId(42, 'material_page/1'),
      ]),
      isEmpty,
    );

    // 题目图片保留；来源讨论与材料页各有一条关联。
    final questionRow = db.select('SELECT * FROM question WHERE id = ?', [
      question,
    ]).single;
    expect(jsonDecode(questionRow['image_hashes_json']! as String), [
      sampleImageHash,
    ]);
    final links = {
      for (final row in db.select(
        "SELECT kind, source_table, target_id, target_table FROM link "
        "WHERE source_id = ?",
        [question],
      ))
        '${row['kind']}|${row['target_table']}|${row['target_id']}': true,
    };
    expect(links, contains('about|material_page|$page'));
    expect(links, contains('origin|message|$messageStem'));

    // 批改结论合成 `grading_json`，提示层级收敛为是否用过提示。
    final attemptRow = db.select('SELECT * FROM attempt WHERE id = ?', [
      attempt,
    ]).single;
    expect(attemptRow['used_hint'], 1);
    expect(attemptRow['approach'], '直接用条件概率公式');
    expect(jsonDecode(attemptRow['grading_json']! as String), {
      'result': 'partial',
      'basis': '结果正确，缺少代入步骤',
    });
    expect(attemptRow['image_hashes_json'], '[]');

    // 求助线程显式指向作答；记忆出处保留成 origin 关联。
    expect(
      db.select('SELECT attempt_id FROM conversation WHERE id = ?', [
        sampleId(42, 'conversation/2'),
      ]).single['attempt_id'],
      attempt,
    );
    expect(
      db.select(
        "SELECT 1 FROM link WHERE kind = 'origin' AND source_table = 'memory' "
        'AND target_table = ? AND target_id = ?',
        ['message', messageHint],
      ),
      isNotEmpty,
    );
    expect(
      db.select(
        'SELECT 1 FROM link WHERE kind = ? AND source_table = ? '
        'AND source_id = ? AND target_table = ? AND target_id = ?',
        [
          'about',
          'plan_item',
          sampleId(42, 'plan_item/1'),
          'question',
          question,
        ],
      ),
      isNotEmpty,
    );

    // 消息 JSON：停写的键被清掉，认识的键与引用改成新写法。
    final payload = jsonDecode(
      db.select('SELECT structured_json FROM message WHERE id = ?', [
            messageHint,
          ]).single['structured_json']!
          as String,
    ) as Map<String, Object?>;
    for (final removed in const [
      'help_kind',
      'question_id',
      'attempt_id',
      'next_steps',
      'note_material_id',
    ]) {
      expect(payload, isNot(contains(removed)), reason: '$removed 不再写入');
    }
    final citations = (payload['citations']! as List)
        .cast<Map<String, Object?>>();
    expect(citations.single['ref'], 'material_page/$page');
    expect(citations.single['quote'], '条件概率：P(A|B) = P(AB) / P(B)。');

    // 升级后照旧要求确认重建云端。
    final meta = {
      for (final row in db.select('SELECT key, value FROM app_meta'))
        row['key']: row['value'],
    };
    expect(meta['schema_version'], '43');
    expect(meta['sync_protocol_version'], '2');
    expect(meta['sync_restore_pending'], '1');
    expect(meta.containsKey('day_cutoff_hour'), isFalse);
  });

  test('当前结构样本与 drift 建出的结构一致，数据包能通过恢复预检', () async {
    final db = sqlite.sqlite3.open(
      _samplePath(43, 'db'),
      mode: sqlite.OpenMode.readOnly,
    );
    addTearDown(db.close);
    expect(db.select('PRAGMA user_version').single.values.single, 43);
    expect(_tableNames(db), schemaTableNames());
    expect(_indexNames(db), schemaIndexNames());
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

    final staged = await _stageSample(43);
    addTearDown(() => staged.dir.delete(recursive: true));
    final service = DataPackageService(
      filesDir: staged.dir.path,
      dbPath: staged.dbPath,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    final inspection = await service.inspectPackageFile(
      _samplePath(43, 'zhixin.zip'),
    );
    addTearDown(inspection.dispose);
    expect(inspection.schemaVersion, 43);
    expect(
      inspection.assets.keys.single,
      assetZipPath(sampleImageHash, sharded: true),
    );
    expect(inspection.assets, hasLength(1));
    expect(inspection.expectedRows['question'], greaterThan(0));
  });

  test('样本压缩包的清单字段按导出时的结构版本写入', () {
    Map<String, Object?> manifest(int version) {
      final archive = ZipDecoder().decodeBytes(
        File(_samplePath(version, 'zhixin.zip')).readAsBytesSync(),
      );
      final file = archive.findFile('manifest.json')!;
      return jsonDecode(utf8.decode(file.readBytes()!)) as Map<String, Object?>;
    }

    final legacy = manifest(35);
    expect(legacy['schema_version'], 35);
    expect(legacy['app_version'], '0.5.0');
    expect(legacy['kind'], 'repository');
    expect(legacy['image_count'], 0);
    expect(legacy.containsKey('format_version'), isFalse);

    final v42 = manifest(42);
    expect(v42['schema_version'], 42);
    expect(v42['asset_count'], 1);
    expect(v42['assets'], {
      assetZipPath(sampleImageHash, sharded: true): sampleImageHash,
    });
    expect(v42.containsKey('format_version'), isFalse);

    final v43 = manifest(43);
    expect(v43['format_version'], 1);
    expect(v43['schema_version'], 43);
    expect(v43['asset_count'], 1);
  });
}

String _samplePath(int version, String extension) =>
    p.join(samplesDirectory, 'zhixin_$version.$extension');

/// 把样本库复制到隔离目录，并把包内附件解到同目录，返回升级需要的路径。
Future<({Directory dir, String dbPath, String assetsDir})> _stageSample(
  int version,
) async {
  final dir = await Directory.systemTemp.createTemp('zhixin_sample_$version');
  final dbPath = p.join(dir.path, 'zhixin.db');
  await File(_samplePath(version, 'db')).copy(dbPath);
  final assetsDir = p.join(dir.path, assetsDirName);
  final archive = ZipDecoder().decodeBytes(
    File(_samplePath(version, 'zhixin.zip')).readAsBytesSync(),
  );
  for (final file in archive.files) {
    if (file.isDirectory || !file.name.startsWith('$assetsDirName/')) continue;
    final target = File(p.join(dir.path, file.name));
    await target.parent.create(recursive: true);
    await target.writeAsBytes(file.readBytes()!, flush: true);
  }
  return (dir: dir, dbPath: dbPath, assetsDir: assetsDir);
}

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

/// 升级后的结构与当前 43 一致：表、索引、外键，以及没有残留的旧对象。
void _expectUpgradedSchema(sqlite.Database db) {
  expect(db.select('PRAGMA user_version').single.values.first, 43);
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
  expect(triggers, isEmpty, reason: '升级后的库不应留下触发器或视图');
}

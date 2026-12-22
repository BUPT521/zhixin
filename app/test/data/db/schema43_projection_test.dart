import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/db/schema_upgrade.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

/// schema 42 到 43 的投影：标签数组与站内链接搬进 `link`、材料页主键重算、
/// 软删除沿外键级联、设置行搬进 `setting`、坏 JSON 记一条计数。
///
/// 这是当前发布版本实际会走的升级路径（v42 旧库 → v43），因此用
/// `test/data/samples/schema_42.sql` 的建表语句手工造一份旧库，逐项核对结果。
void main() {
  const samplesDirectory = 'test/data/samples';
  const t1 = '2026-12-18T10:00:00.000Z';
  const t2 = '2026-12-19T10:00:00.000Z';
  final now = DateTime.utc(2027, 1, 5, 9);

  late Directory dir;
  sqlite.Database? upgraded;
  late String firstPageHash;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_projection_43_');
    final dbPath = p.join(dir.path, 'zhixin.db');
    final assetsDir = p.join(dir.path, 'assets');
    final firstPageBytes = Uint8List.fromList(utf8.encode('第一页配图'));
    firstPageHash = AssetStore.hashBytes(firstPageBytes);
    final questionBytes = Uint8List.fromList(utf8.encode('题目配图'));
    final questionHash = AssetStore.hashBytes(questionBytes);
    await AssetStore.writeFileAtomic(assetsDir, firstPageHash, firstPageBytes);
    await AssetStore.writeFileAtomic(assetsDir, questionHash, questionBytes);

    // 消息载荷里带旧投影的关联字段：升级要把这些键从 structured_json 里去掉。
    final notePayload = jsonEncode({
      'help_kind': 'hint',
      'text': '先看定义',
      'question_id': 'q1',
      'attempt_id': 'a1',
      'note_material_id': 'm1',
      'note_receipt_id': 'r1',
      'next_steps': ['再看一遍'],
    });
    final legacy = sqlite.sqlite3.open(dbPath);
    try {
      legacy.execute(
        File(p.join(samplesDirectory, 'schema_42.sql')).readAsStringSync(),
      );
      // 一次 execute 带多条没有参数的语句（sqlite3 的 execute 支持批量语句）。
      legacy.execute('''
INSERT INTO learning_goal (id, title, target_date, created_at, updated_at)
  VALUES ('g1', '高等数学 · 极限', '2027-01-10', '$t1', '$t1');
INSERT INTO material (id, goal_id, title, source_kind, source_file_name,
  last_read_page, total_pages, parse_status, created_at, updated_at)
  VALUES ('m1', 'g1', '极限讲义', 'pdf', '讲义.pdf', 1, 3, 'ready', '$t1', '$t2');
INSERT INTO material (id, title, source_kind, last_read_page, total_pages,
  parse_status, created_at, updated_at, deleted_at)
  VALUES ('m2', '手写笔记', 'manual', 1, 0, 'ready', '$t1', '$t2', '$t2');
INSERT INTO material_page (id, material_id, page_no, label, content,
  image_hash, created_at, updated_at)
  VALUES ('p1', 'm1', 1, '', '第一页正文', '$firstPageHash', '$t1', '$t2');
INSERT INTO material_page (id, material_id, page_no, label, content,
  created_at, updated_at)
  VALUES ('p2', 'm1', 2, '', '第二页正文', '$t1', '$t2');
INSERT INTO material_page (id, material_id, page_no, label, content,
  created_at, updated_at)
  VALUES ('p3', 'm2', 1, '', '笔记正文', '$t1', '$t2');
INSERT INTO conversation (id, goal_id, material_id, title, created_at,
  updated_at)
  VALUES ('c1', 'g1', 'm1', '讨论一', '$t1', '$t2');
INSERT INTO question (id, goal_id, material_id, page_no, origin_link, stem,
  image_hashes_json, reference_solution, tags, mastery, interval_days,
  review_count, created_at, updated_at)
  VALUES ('q1', 'g1', 'm1', 1, 'zhixin://conversation/c1#msg1', '求极限',
    '["$questionHash"]', '', '[" 极限 ","导数",""]', 'basic', 0, 3,
    '$t1', '$t2');
INSERT INTO question (id, goal_id, material_id, page_no, stem, tags,
  created_at, updated_at)
  VALUES ('q2', 'g1', 'm1', 2, '另一题', '不是JSON', '$t1', '$t2');
INSERT INTO question (id, stem, created_at, updated_at, deleted_at)
  VALUES ('q3', '已删题目', '$t1', '$t2', '$t2');
INSERT INTO question (id, stem, tags, created_at, updated_at)
  VALUES ('q4', '标签重复', '["极限"," 极限 "]', '$t1', '$t2');
INSERT INTO attempt (id, question_id, source_message_id, answer_text,
  solution_note, is_correct, used_hint, feedback, model_result, model_basis,
  created_at, updated_at)
  VALUES ('a1', 'q1', 'msg1', '答案一', '先看定义', 1, 1, '很好', 'correct',
    '步骤完整', '$t1', '$t2');
INSERT INTO attempt (id, question_id, source_message_id, answer_text,
  solution_note, created_at, updated_at)
  VALUES ('a2', 'q2', NULL, '答案二', '', '$t1', '$t2');
INSERT INTO attempt (id, question_id, answer_text, solution_note,
  created_at, updated_at)
  VALUES ('a3', 'q3', '答案三', '', '$t1', '$t1');
INSERT INTO conversation (id, attempt_id, title, created_at, updated_at)
  VALUES ('c3', 'a3', '求助线程', '$t1', '$t2');
INSERT INTO message (id, conversation_id, role, content, created_at, updated_at)
  VALUES ('msg1', 'c1', 'user', '求极限', '$t1', '$t1');
INSERT INTO message (id, conversation_id, role, help_kind, content,
  structured_json, created_at, updated_at)
  VALUES ('msg2', 'c1', 'assistant', 'hint', '提示', '$notePayload', '$t2', '$t2');
INSERT INTO message (id, conversation_id, role, content, created_at, updated_at)
  VALUES ('msg3', 'c3', 'assistant', '求助', '$t1', '$t1');
INSERT INTO message (id, conversation_id, role, content, structured_json,
  created_at, updated_at)
  VALUES ('msg4', 'c1', 'assistant', '坏载荷', '不是JSON', '$t2', '$t2');
INSERT INTO plan_item (id, question_id, title, status, created_at, updated_at)
  VALUES ('pi1', 'q1', '复习极限', 'todo', '$t1', '$t2');
INSERT INTO memory (id, content, is_pinned, link, created_at, updated_at)
  VALUES ('mem1', '先看定义', 0, 'zhixin://question/q1', '$t1', '$t2');
INSERT INTO memory (id, content, is_pinned, link, created_at, updated_at)
  VALUES ('mem2', '坏链接', 0, '不是链接', '$t1', '$t2');
INSERT INTO app_meta (key, value, updated_at) VALUES
  ('persona.items',
    '[{"id":"custom","label":"自定义"},{"id":"大写ID"}]', '$t1'),
  ('persona.active', 'custom', '$t1'),
  ('sync_last_seq', '88', '$t1'),
  ('keep_key', '1', '$t1');
PRAGMA user_version = 42;
''');
    } finally {
      legacy.close();
    }

    await upgradeClientDatabaseIfNeeded(
      path: dbPath,
      assetsDir: assetsDir,
      clock: () => now,
      inCurrentIsolate: true,
    );
    upgraded = sqlite.sqlite3.open(dbPath);
  });

  tearDown(() {
    upgraded?.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  sqlite.Database database() => upgraded!;

  List<Map<String, Object?>> rows(String sql, [List<Object?>? arguments]) => [
    for (final row in database().select(sql, arguments ?? const [])) row,
  ];

  Map<String, Object?> single(String sql, [List<Object?>? arguments]) =>
      database().select(sql, arguments ?? const []).single;

  test('标签数组与站内链接搬进 link：去重、跳过空名、出处指向消息与题目', () {
    final tags = rows('SELECT name, is_pinned FROM tag ORDER BY name');
    expect(tags.map((row) => [row['name'], row['is_pinned']]), [
      ['导数', 0],
      ['极限', 0],
      ['高等数学 · 极限', 1],
    ]);

    // 目标与题目、材料、讨论之间的标签关联都是一条 kind = tag 的 link。
    expect(single("SELECT COUNT(*) AS n FROM link WHERE kind = 'tag'")['n'], 7);
    expect(
      rows(
        "SELECT COUNT(*) AS n FROM link WHERE kind = 'tag' "
        "AND source_table = 'question' AND source_id = 'q1'",
      ).single['n'],
      3,
      reason: '同一道题的目标标签与两个知识点标签各一条 link，空名不建链',
    );
    // 规范化之后同名的两个标签收敛到同一行，同一来源到同一目标只留一条 link。
    expect(
      rows(
        "SELECT target_id FROM link WHERE kind = 'tag' "
        "AND source_table = 'question' AND source_id = 'q4'",
      ).map((row) => row['target_id']),
      [uuidV5('tag|极限')],
    );

    // 题目的 origin_link 指向讨论里的消息；记忆的 link 指向题目。
    expect(
      rows(
        "SELECT source_table, source_id, target_table, target_id FROM link "
        "WHERE kind = 'origin' ORDER BY source_table, source_id",
      ).map(
        (row) => [
          row['source_table'],
          row['source_id'],
          row['target_table'],
          row['target_id'],
        ],
      ),
      [
        ['material', 'm1', 'message', 'msg2'],
        ['memory', 'mem1', 'question', 'q1'],
        ['question', 'q1', 'message', 'msg1'],
      ],
    );

    // `about` 关联：页存在时指向重算后的页主键，否则退回材料本身。
    expect(
      single(
        "SELECT target_table, target_id FROM link WHERE kind = 'about' "
        "AND source_table = 'question' AND source_id = 'q1'",
      )['target_id'],
      materialPageId('m1', 1),
    );
    expect(
      single(
        "SELECT target_id FROM link WHERE kind = 'about' "
        "AND source_table = 'question' AND source_id = 'q2'",
      )['target_id'],
      materialPageId('m1', 2),
    );
    expect(
      single(
        "SELECT target_table, target_id FROM link WHERE kind = 'about' "
        "AND source_table = 'conversation' AND source_id = 'c1'",
      ).values.toList(),
      ['material', 'm1'],
    );
    expect(
      single(
        "SELECT target_id FROM link WHERE kind = 'about' "
        "AND source_table = 'plan_item' AND source_id = 'pi1'",
      )['target_id'],
      'q1',
    );
  });

  test('行内容：页主键重算、材料类型收口、尝试合并批改、消息载荷去掉旧字段', () {
    expect(
      rows('SELECT id FROM material_page ORDER BY id').map((row) => row['id']),
      [
        materialPageId('m1', 1),
        materialPageId('m1', 2),
        materialPageId('m2', 1),
      ]..sort(),
    );
    expect(
      single("SELECT image_hashes_json FROM material_page WHERE id = ?", [
        materialPageId('m1', 1),
      ])['image_hashes_json'],
      '["$firstPageHash"]',
    );
    expect(
      single("SELECT image_hashes_json FROM material_page WHERE id = ?", [
        materialPageId('m1', 2),
      ])['image_hashes_json'],
      '[]',
    );

    // manual 收口成 note；旧列不再保留。
    expect(
      rows('SELECT id, source_kind FROM material ORDER BY id')
          .map((row) => [row['id'], row['source_kind']]),
      [
        ['m1', 'pdf'],
        ['m2', 'note'],
      ],
    );
    final materialColumns = {
      for (final row in rows('PRAGMA table_info("material")')) row['name'],
    };
    expect(materialColumns, isNot(contains('total_pages')));
    expect(materialColumns, isNot(contains('parse_status')));

    // 尝试：solution_note 改名 approach，model_result/model_basis 合并成 grading_json。
    final attempt = single(
      "SELECT answer_text, approach, grading_json, image_hashes_json, used_hint "
      "FROM attempt WHERE id = 'a1'",
    );
    expect(attempt['answer_text'], '答案一');
    expect(attempt['approach'], '先看定义');
    expect(
      attempt['grading_json'],
      jsonEncode({'result': 'correct', 'basis': '步骤完整'}),
    );
    expect(attempt['image_hashes_json'], '[]');
    expect(attempt['used_hint'], 1);
    expect(
      single(
        "SELECT grading_json FROM attempt WHERE id = 'a2'",
      )['grading_json'],
      isNull,
      reason: '两者都为空时不写一条空的批改 JSON',
    );
    expect(
      single("SELECT approach FROM attempt WHERE id = 'a2'")['approach'],
      '',
    );

    // 消息载荷：旧投影里的 question_id/attempt_id/note_material_id 等键被去掉。
    final structured =
        single(
              "SELECT structured_json FROM message WHERE id = 'msg2'",
            )['structured_json']
            as String;
    final payload = jsonDecode(structured) as Map<String, Object?>;
    expect(payload, isNotEmpty);
    expect(payload.keys, isNot(contains('question_id')));
    expect(payload.keys, isNot(contains('attempt_id')));
    expect(payload.keys, isNot(contains('note_material_id')));
    expect(payload.keys, isNot(contains('note_receipt_id')));
    expect(payload.keys, isNot(contains('next_steps')));
  });

  test('软删除沿外键级联，设置搬进 setting，损坏的 JSON 记进 app_meta', () {
    // 题目被删 → 尝试被删 → 求助讨论被删 → 讨论里的消息被删；材料被删 → 页被删。
    for (final table in ['attempt', 'conversation', 'message']) {
      final id = switch (table) {
        'attempt' => 'a3',
        'conversation' => 'c3',
        _ => 'msg3',
      };
      final row = single(
        'SELECT deleted_at, updated_at FROM $table WHERE id = ?',
        [id],
      );
      expect(row['deleted_at'], t2, reason: '$table 应随上一级软删除');
      expect(row['updated_at'], t2, reason: '级联删除同时刷新更新时间');
    }
    expect(
      single("SELECT deleted_at FROM material_page WHERE id = ?", [
        materialPageId('m2', 1),
      ])['deleted_at'],
      t2,
      reason: '材料被删时它下面的页一并软删除',
    );

    final settings = rows('SELECT key, value_json FROM setting ORDER BY key')
        .map((row) => [row['key'], row['value_json']])
        .toList();
    expect(settings, [
      [
        'persona.active',
        jsonEncode({'id': 'custom'}),
      ],
      [
        'persona.item.custom',
        jsonEncode({'id': 'custom', 'label': '自定义'}),
      ],
    ]);
    expect(
      single("SELECT id FROM setting WHERE key = 'persona.active'")['id'],
      uuidV5('setting|persona.active'),
      reason: '设置行主键按键名算成确定性标识',
    );

    final meta = {
      for (final row in rows('SELECT key, value FROM app_meta'))
        row['key'] as String: row['value'] as String,
    };
    expect(meta['schema_version'], '$zhixinSchemaVersion');
    expect(meta['sync_protocol_version'], '2');
    expect(meta['sync_restore_pending'], '1');
    // 三处坏值：题目标签数组、消息载荷、记忆链接，各记一次。
    expect(meta['schema43_projection_invalid'], '3');
    expect(meta['keep_key'], '1');
    expect(meta, isNot(contains('sync_last_seq')), reason: '同步游标不随旧库搬进新库');
    expect(meta, isNot(contains('persona.items')), reason: '人格条目搬进 setting 表');
  });

  test('每一条搬运后的业务行都排进 sync_outbox，旧表不再存在', () {
    const synced = [
      'setting',
      'tag',
      'material',
      'material_page',
      'question',
      'attempt',
      'conversation',
      'message',
      'plan_item',
      'memory',
      'link',
    ];
    var expected = 0;
    for (final table in synced) {
      expected += single('SELECT COUNT(*) AS n FROM $table')['n']! as int;
    }
    expect(
      single('SELECT COUNT(*) AS n FROM sync_outbox')['n'],
      expected,
      reason: '升级搬进来的行要重新进入待推送队列',
    );
    expect(
      rows(
        "SELECT COUNT(*) AS n FROM sync_outbox GROUP BY table_name, row_id "
        'HAVING n > 1',
      ),
      isEmpty,
      reason: '同一张表的同一主键只排一次',
    );

    final tables = {
      for (final row in rows(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%'",
      ))
        row['name'] as String,
    };
    expect(
      tables,
      isNot(
        contains(
          anyOf([
            'learning_goal',
            'knowledge_tag',
            'question_tag',
            'study_log',
          ]),
        ),
      ),
    );
    expect({
      for (final row in rows('PRAGMA table_info("question")')) row['name'],
    }, isNot(contains(anyOf(['goal_id', 'material_id', 'page_no', 'tags']))));
  });
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/application/persona_catalog.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/settings_repository.dart';
import 'package:zhixin/domain/models/persona.dart';
import 'package:zhixin/domain/rules/builtin_personas.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

import '../support/test_db.dart';

/// 人格设置改存同步表 `setting`（清单 B15）：每个自定义人格一行，
/// `persona.active` 一行；内置人格与默认值不预写，写入登记 `sync_outbox`。
const _customPersona = Persona(
  id: 'accept-captain',
  name: '验收船长',
  description: '语气沉稳，结尾带固定称呼',
  author: '验收样例',
  text: '称呼用户为船员，每次回答最后单独一行写验收船长。',
);

const _otherPersona = Persona(
  id: 'brief-two',
  name: '两句说完',
  description: '最多两句话',
  author: '验收样例',
  text: '每次回答最多两句话。',
);

Future<List<Map<String, Object?>>> _settingRows(RawExecutor db) =>
    db.rawQuery('SELECT * FROM setting ORDER BY "key"');

Future<int> _settingRowCount(RawExecutor db) async =>
    (await db.rawQuery('SELECT COUNT(*) AS n FROM setting')).single['n']!
        as int;

Future<int> _outboxCount(RawExecutor db, {String table = 'setting'}) async =>
    (await db.rawQuery(
          'SELECT COUNT(*) AS n FROM sync_outbox WHERE table_name = ?',
          [table],
        )).single['n']!
        as int;

/// 按升级投影的口径写入一行账号级设置：主键由 `setting|<key>` 推出。
Future<void> _insertProjectedSetting(
  RawExecutor db,
  String key,
  Map<String, Object?> value,
) => insertRow(db, 'setting', {
  'id': uuidV5('setting|$key'),
  'key': key,
  'value_json': jsonEncode(value),
  'created_at': '2026-11-16T10:00:00.000Z',
  'updated_at': '2026-11-16T10:00:00.000Z',
});

PersonaCatalog _catalog(TestRig rig) => PersonaCatalog(
  store: SettingsPersonaStore(SettingsRepository(rig.db), rig.transactions),
);

void main() {
  test('setting 表为空时启动不预写任何行，默认启用温和讲题', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final catalog = _catalog(rig);

    await catalog.load();
    expect(await _settingRowCount(rig.raw), 0, reason: '不预写内置人格与默认值');
    expect(await _outboxCount(rig.raw), 0, reason: '没有写入就没有同步队列');
    final legacy = await rig.raw.rawQuery(
      "SELECT COUNT(*) AS n FROM app_meta "
      "WHERE \"key\" IN ('persona.items', 'persona.active')",
    );
    expect(legacy.single['n'], 0, reason: '人格不再写 app_meta');
    expect(catalog.items.map((persona) => persona.id), [
      'calm-teacher',
      'brief-coach',
      'socratic-guide',
      'outline-reviewer',
    ]);
    expect(catalog.activeId, defaultPersonaId);
    expect(catalog.active!.name, '温和讲题');

    // 读不到时不写默认值：再读一次仍然没有行。
    await catalog.loadActiveText();
    expect(await _settingRowCount(rig.raw), 0);
  });

  test('新建自定义人格写一行 setting，键、主键与值符合投影口径', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final catalog = _catalog(rig);

    await catalog.save(_customPersona);
    final rows = await _settingRows(rig.raw);
    expect(rows, hasLength(1), reason: '一个自定义人格一行');
    final row = rows.single;
    expect(row['key'], 'persona.item.accept-captain');
    expect(row['id'], uuidV5('setting|persona.item.accept-captain'));
    expect(row['deleted_at'], isNull);
    expect(row['created_at'], isNotEmpty);
    expect(row['updated_at'], isNotEmpty);
    expect(decodeSettingValue(row['value_json']), {
      'id': 'accept-captain',
      'name': '验收船长',
      'description': '语气沉稳，结尾带固定称呼',
      'author': '验收样例',
      'text': '称呼用户为船员，每次回答最后单独一行写验收船长。',
    });

    // 另开一个目录重读：设备重启或换实例之后仍能读到这份人格。
    final reloaded = _catalog(rig);
    await reloaded.load();
    expect(
      reloaded.items.map((persona) => persona.id),
      contains('accept-captain'),
    );
    expect(reloaded.items.last.name, '验收船长');
    expect(reloaded.problem, isNull);
  });

  test('激活写 persona.active {"id": ...}，停用写 {"id": null}', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final catalog = _catalog(rig);
    await catalog.load();

    await catalog.setActive('brief-coach');
    var active = await rig.raw.rawQuery(
      'SELECT * FROM setting WHERE "key" = ?',
      [personaActiveKey],
    );
    expect(active, hasLength(1));
    expect(active.single['id'], uuidV5('setting|persona.active'));
    expect(decodeSettingValue(active.single['value_json']), {
      'id': 'brief-coach',
    });

    await catalog.setActive(null);
    active = await rig.raw.rawQuery('SELECT * FROM setting WHERE "key" = ?', [
      personaActiveKey,
    ]);
    expect(decodeSettingValue(active.single['value_json']), {'id': null});
    expect(await _settingRowCount(rig.raw), 1, reason: '停用改同一行，不新增行');

    final disabled = _catalog(rig);
    await disabled.load();
    expect(disabled.active, isNull);
  });

  test('写人格设置后 sync_outbox 出现 setting 行', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final catalog = _catalog(rig);
    await catalog.load();
    expect(await _outboxCount(rig.raw), 0, reason: '读取不登记同步队列');

    await catalog.save(_customPersona);
    var outbox = await rig.raw.rawQuery(
      'SELECT table_name, row_id FROM sync_outbox ORDER BY row_id',
    );
    expect(outbox, hasLength(1));
    expect(outbox.single['table_name'], 'setting');
    expect(
      outbox.single['row_id'],
      uuidV5('setting|persona.item.accept-captain'),
      reason: '登记的行主键与 setting 行一致',
    );

    await catalog.setActive('accept-captain');
    outbox = await rig.raw.rawQuery(
      'SELECT table_name, row_id FROM sync_outbox ORDER BY row_id',
    );
    expect(await _outboxCount(rig.raw), 2);
    expect(
      outbox.map((row) => row['row_id']),
      contains(uuidV5('setting|persona.active')),
    );
  });

  test('删除自定义人格软删这一行，删除事实也登记同步，正在启用时停用', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final catalog = _catalog(rig);
    await catalog.load();
    await catalog.save(_customPersona);
    await catalog.setActive('accept-captain');

    await catalog.delete('accept-captain');
    final rows = await rig.raw.rawQuery(
      'SELECT * FROM setting WHERE "key" = ?',
      ['persona.item.accept-captain'],
    );
    expect(rows, hasLength(1), reason: '软删保留行与删除时刻');
    expect(rows.single['deleted_at'], isNotNull);
    expect(
      catalog.items.map((persona) => persona.id),
      isNot(contains('accept-captain')),
    );
    expect(catalog.active, isNull);
    expect(
      decodeSettingValue(
        (await rig.raw.rawQuery(
          'SELECT value_json FROM setting WHERE "key" = ?',
          [personaActiveKey],
        )).single['value_json'],
      ),
      {'id': null},
    );
    expect(await _outboxCount(rig.raw), 2, reason: '删除行与启用项都待同步');

    // 软删之后重读：这份人格不再出现在清单里。
    final reloaded = _catalog(rig);
    await reloaded.load();
    expect(
      reloaded.items.map((persona) => persona.id),
      isNot(contains('accept-captain')),
    );
    expect(reloaded.active, isNull);
  });

  test('写人格设置的提交会广播 setting 表变更', () async {
    final committed = <Set<String>>[];
    final rig = await openTestRig(onCommitted: committed.add);
    addTearDown(rig.close);
    final catalog = _catalog(rig);
    await catalog.load();
    await pumpEventQueue();
    expect(committed, isEmpty, reason: '读取不提交');

    await catalog.save(_customPersona);
    await pumpEventQueue();
    expect(committed, isNotEmpty);
    expect(committed.last, contains('setting'));
  });

  test('投影之后：setting 里已有的人格与启用项运行时可读，读取不新增行', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    // 按 schema_upgrade.dart 的 v42→v43 投影口径直接写入。
    await _insertProjectedSetting(
      rig.raw,
      personaItemKey('accept-captain'),
      _customPersona.toJson(),
    );
    await _insertProjectedSetting(rig.raw, personaActiveKey, {
      'id': 'accept-captain',
    });

    final catalog = _catalog(rig);
    await catalog.load();
    expect(catalog.problem, isNull);
    expect(catalog.items.map((persona) => persona.id), [
      'calm-teacher',
      'brief-coach',
      'socratic-guide',
      'outline-reviewer',
      'accept-captain',
    ]);
    expect(catalog.activeId, 'accept-captain');
    expect(catalog.active!.text, _customPersona.text);
    expect(await _settingRowCount(rig.raw), 2, reason: '读取路径不写库');

    // 编辑投影进来的那份人格：未知成员原样保留（A3）。
    await insertRow(rig.raw, 'setting', {
      'id': uuidV5('setting|persona.item.accept-captain'),
      'key': 'persona.item.accept-captain',
      'value_json': jsonEncode({
        ..._customPersona.toJson(),
        'future_field': '保持',
      }),
      'created_at': '2026-11-16T10:00:00.000Z',
      'updated_at': '2026-11-16T10:00:00.000Z',
    }, replace: true);
    await catalog.load();
    await catalog.save(
      const Persona(
        id: 'accept-captain',
        name: '验收船长（改）',
        description: '语气沉稳，结尾带固定称呼',
        author: '验收样例',
        text: '称呼用户为船员，每次回答最后单独一行写验收船长。',
      ),
    );
    final saved = decodeSettingValue(
      (await rig.raw.rawQuery(
        'SELECT value_json FROM setting WHERE "key" = ?',
        ['persona.item.accept-captain'],
      )).single['value_json'],
    );
    expect(saved!['name'], '验收船长（改）');
    expect(saved['future_field'], '保持');
  });

  test('value_json 顶层不是对象时按未写入处理，坏行跳过并说明', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    await insertRow(rig.raw, 'setting', {
      'id': uuidV5('setting|persona.active'),
      'key': personaActiveKey,
      'value_json': jsonEncode('brief-coach'),
      'created_at': '2026-11-16T10:00:00.000Z',
      'updated_at': '2026-11-16T10:00:00.000Z',
    });
    await insertRow(rig.raw, 'setting', {
      'id': uuidV5('setting|persona.item.broken'),
      'key': 'persona.item.broken',
      'value_json': '不是 JSON',
      'created_at': '2026-11-16T10:00:00.000Z',
      'updated_at': '2026-11-16T10:00:00.000Z',
    });
    final settings = SettingsRepository(rig.db);
    expect(await settings.settingValue(personaActiveKey), isNull);

    final catalog = _catalog(rig);
    await catalog.load();
    expect(catalog.activeId, defaultPersonaId, reason: '值不是对象时回落默认值');
    expect(catalog.problem, contains('1 条自定义人格设置读不出来'));
    expect(catalog.items, hasLength(4));
    expect(await _settingRowCount(rig.raw), 2, reason: '读取路径不删坏行');

    // 坏行按前缀仍能列出来，重置时一并删掉。
    final rows = await settings.settingValues(personaItemPrefix);
    expect(rows.keys, ['persona.item.broken']);
    expect(rows.values.single, isNull);
  });

  test('重置为内置人格软删所有自定义行（含坏行）并写入明确停用值', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final catalog = _catalog(rig);
    await catalog.load();
    await catalog.save(_customPersona);
    await catalog.save(_otherPersona);
    await catalog.setActive('accept-captain');
    await insertRow(rig.raw, 'setting', {
      'id': uuidV5('setting|persona.item.broken'),
      'key': 'persona.item.broken',
      'value_json': '不是 JSON',
      'created_at': '2026-11-16T10:00:00.000Z',
      'updated_at': '2026-11-16T10:00:00.000Z',
    });

    await catalog.resetToBuiltins();
    final alive = await rig.raw.rawQuery(
      "SELECT \"key\" FROM setting "
      "WHERE \"key\" LIKE 'persona.item.%' AND deleted_at IS NULL",
    );
    expect(alive, isEmpty, reason: '自定义行（含坏行）全部软删');
    expect(
      decodeSettingValue(
        (await rig.raw.rawQuery(
          'SELECT value_json FROM setting WHERE "key" = ?',
          [personaActiveKey],
        )).single['value_json'],
      ),
      {'id': null},
    );
    expect(catalog.problem, isNull);
    expect(catalog.items, hasLength(4));
    expect(catalog.active, isNull);
    expect(
      await _outboxCount(rig.raw),
      greaterThanOrEqualTo(4),
      reason: '删除与停用都登记同步队列',
    );
  });

  test('读不到返回空、不合规的键不读，写入不合规的键被拒绝', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final settings = SettingsRepository(rig.db);

    expect(await settings.settingValue('persona.active'), isNull);
    expect(await settings.settingValue('Persona.Active'), isNull);
    expect(await settings.settingValues('persona.'), isEmpty);
    expect(await _settingRowCount(rig.raw), 0, reason: '读不到时不写默认值');

    await expectLater(
      rig.transactions.run((txn) async {
        await settings.setSetting('Persona Active', {'id': null}, txn);
        return txn.result();
      }),
      throwsA(isA<ArgumentError>()),
    );
    expect(await _settingRowCount(rig.raw), 0);
  });
}

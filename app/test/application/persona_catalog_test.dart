import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/persona_catalog.dart';
import 'package:zhixin/domain/models/persona.dart';
import 'package:zhixin/domain/rules/builtin_personas.dart';

/// 测试用的内存人格存储：按下发与读出都是 JSON 文本保存，能模拟读不出来的行。
class _MemoryPersonaStore implements PersonaStore {
  final Map<String, String> rows = {};

  @override
  Future<Map<String, Object?>?> read(String key) async => _decode(rows[key]);

  @override
  Future<Map<String, Map<String, Object?>?>> readAll(String prefix) async => {
    for (final entry in rows.entries)
      if (entry.key.startsWith(prefix)) entry.key: _decode(entry.value),
  };

  @override
  Future<void> merge(String key, Map<String, Object?> value) async {
    rows[key] = jsonEncode({...?_decode(rows[key]), ...value});
  }

  @override
  Future<void> delete(String key) async => rows.remove(key);
}

Map<String, Object?>? _decode(String? raw) {
  if (raw == null) return null;
  try {
    final value = jsonDecode(raw);
    if (value is! Map) return null;
    return {for (final entry in value.entries) '${entry.key}': entry.value};
  } on FormatException {
    return null;
  }
}

Map<String, Object?> _decodeRow(String raw) =>
    (jsonDecode(raw) as Map).cast<String, Object?>();

const _customPersona = Persona(
  id: 'custom',
  name: '自定义',
  description: '说明',
  author: '作者',
  text: '按这个语气说话。',
);

void main() {
  test('人格文本按码位计数，超过 800 字时说明超出的字数', () {
    expect(validatePersonaText('字' * 800), isNull);
    expect(validatePersonaText('字' * 801), contains('超出上限 1 字'));
    expect(validatePersonaText('字' * 812), contains('812 字'));
    expect(validatePersonaText(''), '人格设定不能为空');
    // 表情按码位计数，不会因为代理对被算成两个字。
    expect(validatePersonaText('😀' * 800), isNull);
    expect(validatePersonaText('😀' * 801), contains('超出上限 1 字'));
  });

  test('人格按 JSON 对象往返，字段缺失或类型不对时读不出来', () {
    final restored = Persona.tryFromJson(_customPersona.toJson());
    expect(restored, isNotNull);
    expect(restored!.id, 'custom');
    expect(restored.name, '自定义');
    expect(restored.text, '按这个语气说话。');
    expect(Persona.tryFromJson('不是 JSON'), isNull);
    expect(Persona.tryFromJson({'id': 1}), isNull);
    expect(
      Persona.tryFromJson({..._customPersona.toJson()}..remove('text')),
      isNull,
      reason: '缺字段的配置读不出来',
    );
  });

  test('四个内置人格不超过上限，也不含改变判分、引用与写入的指令', () {
    expect(builtinPersonas, hasLength(4));
    expect(builtinPersonas.map((persona) => persona.id).toSet(), hasLength(4));
    for (final persona in builtinPersonas) {
      expect(validatePersona(persona), isNull);
      expect(persona.text.runes.length, lessThanOrEqualTo(800));
      for (final forbidden in ['判分', '引用', '写入', '工具', '提交', '不要核对']) {
        expect(
          persona.text,
          isNot(contains(forbidden)),
          reason: '${persona.id} 不能写改变规则的指令',
        );
      }
    }
  });

  test('没有设置行时读取只读，默认启用内置“温和讲题”', () async {
    final store = _MemoryPersonaStore();
    final catalog = PersonaCatalog(store: store);

    // 读取只读：设置表为空时不在读取路径写任何行。
    await catalog.load();
    expect(store.rows, isEmpty, reason: 'load 只读，不预写内置人格与默认值');
    expect(catalog.items.map((persona) => persona.id), [
      'calm-teacher',
      'brief-coach',
      'socratic-guide',
      'outline-reviewer',
    ]);
    expect(catalog.problem, isNull);
    expect(catalog.activeId, defaultPersonaId);
    expect(catalog.active!.name, '温和讲题');
    expect(await catalog.loadActiveText(), isNotNull);
    expect(store.rows, isEmpty, reason: '提示词入口重读也不写库');
  });

  test('切换与停用各写 persona.active 一行，重新读取仍然生效', () async {
    final store = _MemoryPersonaStore();
    final catalog = PersonaCatalog(store: store);
    await catalog.load();

    await catalog.setActive('brief-coach');
    expect(store.rows.keys, [personaActiveKey]);
    expect(_decodeRow(store.rows[personaActiveKey]!), {'id': 'brief-coach'});

    final reloaded = PersonaCatalog(store: store);
    await reloaded.load();
    expect(reloaded.activeId, 'brief-coach');
    expect(reloaded.active!.name, '简短直接');

    await expectLater(
      reloaded.setActive('unknown'),
      throwsA(isA<PersonaNotFound>()),
    );
    expect(reloaded.activeId, 'brief-coach', reason: '未知标识不改变当前启用项');

    // 主动停用写入明确的 {"id": null}，与“没有这一行”区分开。
    await reloaded.setActive(null);
    expect(_decodeRow(store.rows[personaActiveKey]!), {'id': null});
    expect(reloaded.active, isNull);
    final disabled = PersonaCatalog(store: store);
    await disabled.load();
    expect(disabled.active, isNull, reason: '{"id": null} 表示用户主动停用');
    expect(disabled.activeId, isNull);
  });

  test('保存自定义人格只写这一行，未知成员与其它行都不受影响', () async {
    final store = _MemoryPersonaStore();
    final catalog = PersonaCatalog(store: store);
    await catalog.load();
    await catalog.setActive('brief-coach');

    await catalog.save(_customPersona);
    expect(store.rows.keys.toSet(), {
      personaActiveKey,
      personaItemKey('custom'),
    }, reason: '一个自定义人格一行，不整份清单写入');
    final saved = _decodeRow(store.rows[personaItemKey('custom')]!);
    expect(saved['id'], 'custom');
    expect(saved['name'], '自定义');
    expect(saved['text'], '按这个语气说话。');

    // 别的版本写进来的未知成员，再次保存这条人格时原样保留（A3）。
    store.rows[personaItemKey('custom')] = jsonEncode({
      ...saved,
      'future_field': 7,
    });
    await catalog.save(
      const Persona(
        id: 'custom',
        name: '自定义改名',
        description: '说明',
        author: '作者',
        text: '按这个语气说话。',
      ),
    );
    final resaved = _decodeRow(store.rows[personaItemKey('custom')]!);
    expect(resaved['name'], '自定义改名');
    expect(resaved['future_field'], 7);

    final reloaded = PersonaCatalog(store: store);
    await reloaded.load();
    expect(reloaded.items.map((persona) => persona.id), contains('custom'));
    expect(reloaded.items.last.name, '自定义改名');
    expect(reloaded.activeId, 'brief-coach', reason: '保存人格不改当前启用项');

    // 不允许覆盖或删除内置人格。
    await expectLater(
      reloaded.save(
        const Persona(
          id: 'calm-teacher',
          name: '篡改',
          description: '说明',
          author: '作者',
          text: '正文',
        ),
      ),
      throwsA(isA<PersonaValidationException>()),
    );
    await expectLater(
      reloaded.delete('calm-teacher'),
      throwsA(isA<PersonaValidationException>()),
    );
    expect(
      store.rows.containsKey(personaItemKey('calm-teacher')),
      isFalse,
      reason: '内置人格不写进设置',
    );
  });

  test('删除自定义人格软删这一行，正在启用时一并停用', () async {
    final store = _MemoryPersonaStore();
    final catalog = PersonaCatalog(store: store);
    await catalog.load();
    await catalog.save(_customPersona);
    await catalog.setActive('custom');

    await catalog.delete('custom');
    expect(store.rows.containsKey(personaItemKey('custom')), isFalse);
    expect(
      catalog.items.map((persona) => persona.id),
      isNot(contains('custom')),
    );
    expect(catalog.active, isNull);
    expect(_decodeRow(store.rows[personaActiveKey]!), {'id': null});

    await expectLater(
      catalog.delete('custom'),
      throwsA(isA<PersonaNotFound>()),
    );
  });

  test('读不出来的行跳过并说明原因，内置与其它自定义人格照常可用', () async {
    final store = _MemoryPersonaStore();
    final catalog = PersonaCatalog(store: store);
    await catalog.load();
    await catalog.save(_customPersona);
    await catalog.setActive('custom');

    store.rows[personaItemKey('broken')] = '不是 JSON';
    store.rows[personaItemKey('wrong-id')] = jsonEncode({
      ..._customPersona.toJson(),
      'id': 'other',
    });
    await catalog.load();

    expect(catalog.problem, contains('2 条自定义人格设置读不出来'));
    expect(catalog.problem, contains('重置为内置人格'));
    expect(catalog.items.map((persona) => persona.id), [
      'calm-teacher',
      'brief-coach',
      'socratic-guide',
      'outline-reviewer',
      'custom',
    ], reason: '坏行只影响自己，内置人格与其它行保留');
    expect(catalog.activeId, 'custom', reason: '正在启用的人格不受坏行影响');
    expect(store.rows[personaItemKey('broken')], '不是 JSON', reason: '读取路径不写库');

    // 坏行被同标识保存覆盖之后不再算坏行。
    await catalog.save(
      const Persona(
        id: 'broken',
        name: '补回',
        description: '说明',
        author: '作者',
        text: '补回的设定文本。',
      ),
    );
    expect(catalog.problem, contains('1 条自定义人格设置读不出来'));
    expect(catalog.items.map((persona) => persona.id), contains('broken'));
    await catalog.save(
      const Persona(
        id: 'wrong-id',
        name: '补齐',
        description: '说明',
        author: '作者',
        text: '补齐的设定文本。',
      ),
    );
    expect(catalog.problem, isNull, reason: '两行都已修正');
  });

  test('启用项读不出来或指向已删人格时按停用处理，值不是对象时回落默认', () async {
    final store = _MemoryPersonaStore();
    final catalog = PersonaCatalog(store: store);
    await catalog.save(_customPersona);
    await catalog.setActive('custom');

    // 启用项指向已经不存在的人格：视为停用，不悄悄换成默认人格。
    store.rows[personaActiveKey] = jsonEncode({'id': 'gone'});
    await catalog.load();
    expect(catalog.activeId, isNull);

    // 值不是 JSON 对象时按没有写入处理，回落到只读默认值。
    store.rows[personaActiveKey] = jsonEncode('custom');
    await catalog.load();
    expect(catalog.activeId, defaultPersonaId);
    expect(catalog.active!.name, '温和讲题');

    // 缺少 id 成员同样按没有写入处理。
    store.rows[personaActiveKey] = jsonEncode({'other': 1});
    await catalog.load();
    expect(catalog.activeId, defaultPersonaId);
  });

  test('重置为内置人格删掉所有自定义行（含坏行）并写入明确停用值', () async {
    final store = _MemoryPersonaStore();
    final catalog = PersonaCatalog(store: store);
    await catalog.load();
    await catalog.save(_customPersona);
    await catalog.setActive('custom');
    store.rows[personaItemKey('broken')] = '不是 JSON';

    await catalog.resetToBuiltins();

    expect(store.rows.keys, [personaActiveKey], reason: '自定义行全部删除');
    expect(_decodeRow(store.rows[personaActiveKey]!), {'id': null});
    expect(catalog.problem, isNull);
    expect(catalog.items.map((persona) => persona.id), [
      'calm-teacher',
      'brief-coach',
      'socratic-guide',
      'outline-reviewer',
    ]);
    expect(catalog.active, isNull);
  });

  test('人格纯文本编码与解析往返一致，并能自动分配不冲突的标识', () {
    final encoded = encodePersonaPlainText(calmTeacherPersona);
    expect(encoded, contains('知新人格'));
    expect(encoded, contains('名称：温和讲题'));
    expect(encoded, contains('---'));

    final parsed = tryDecodePersonaPlainText(encoded.replaceAll('\n', '\r\n'));
    expect(parsed, isNotNull);
    expect(parsed!.id, 'calm-teacher');
    expect(parsed.name, calmTeacherPersona.name);
    expect(parsed.description, calmTeacherPersona.description);
    expect(parsed.author, calmTeacherPersona.author);
    expect(parsed.text, calmTeacherPersona.text);

    // 只粘贴一段设定正文时保留全文作为设定文本。
    final bodyOnly = tryDecodePersonaPlainText('先说结论再列步骤。\n不要用比喻。');
    expect(bodyOnly, isNotNull);
    expect(bodyOnly!.name, isEmpty);
    expect(bodyOnly.text, '先说结论再列步骤。\n不要用比喻。');
    expect(tryDecodePersonaPlainText('   '), isNull);

    // 复制分享内置人格时自动避开保留标识。
    final allocated = allocateCustomPersonaId(
      preferredId: parsed.id,
      existing: builtinPersonas,
      reservedIds: builtinPersonaIds,
    );
    expect(allocated, 'calm-teacher-2');
    expect(
      allocateCustomPersonaId(
        preferredId: 'bad id!',
        existing: const [
          Persona(
            id: 'custom-1',
            name: '一',
            description: '说',
            author: '我',
            text: '内容',
          ),
        ],
        reservedIds: builtinPersonaIds,
      ),
      'custom-2',
    );
  });
}

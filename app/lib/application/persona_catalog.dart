/// 人格清单与当前启用项：读写通过 [PersonaStore] 完成，不依赖具体数据层或连接。
///
/// 人格是账号级设置，按 01 `setting` 表逐键保存（清单 B15）：每个自定义人格是
/// `persona.item.<人格标识>` 一行，`persona.active` 存 `{"id": "<标识>"}`，用户
/// 主动停用时存 `{"id": null}`。四个内置人格与默认启用的内置“温和讲题”（ADR-0154
/// 决定 2）留在代码里，启动与读取都不落库：没有 `persona.active` 这一行时只读
/// 默认值。组装和复核提示词时只读当前启用项，只有用户主动切换、停用或增改
/// 自定义人格时才写设置。
///
/// 禁用或删除某个自定义人格时按行处理，不再整份清单一起改写：读不出来的行跳过
/// 并记在 [PersonaCatalog.problem] 里，不影响内置人格，也不影响其它行。
library;

import '../domain/models/persona.dart';
import '../domain/rules/builtin_personas.dart';

/// 人格配置的读写口；生产环境由设置仓适配器接入，测试可换成内存实现。
///
/// 读到的值按 JSON 对象处理：顶层不是对象时按没有写入返回空，不抛错也不补写。
abstract interface class PersonaStore {
  /// 读一个键；没有这一行、已经软删或值不是 JSON 对象时返回空。
  Future<Map<String, Object?>?> read(String key);

  /// 按前缀列出没有删除的键与值；值读不出来的行也列出来，值为空。
  Future<Map<String, Map<String, Object?>?>> readAll(String prefix);

  /// 合并写入一个键：值必须是 JSON 对象，行里本版本不认识的成员原样保留（A3）。
  ///
  /// 读取与写入在同一个事务里完成，别的设备同时写这一行时不会丢掉未知成员。
  Future<void> merge(String key, Map<String, Object?> value);

  /// 软删一个键；用于删除自定义人格，内置人格不会走到这里。
  Future<void> delete(String key);
}

/// 当前启用的人格键；值为 `{"id": "<人格标识>"}`，停用时为 `{"id": null}`。
const personaActiveKey = 'persona.active';

/// 自定义人格键的前缀；每个自定义人格一行，键为 `persona.item.<人格标识>`。
const personaItemPrefix = 'persona.item.';

/// 由人格标识拼出设置键。
String personaItemKey(String id) => '$personaItemPrefix$id';

/// 设置键里人格标识的允许写法。
/// 读到不符合这个写法的键按坏数据处理，不当作人格展示。
final RegExp _personaItemIdPattern = RegExp(r'^[a-z0-9_-]{1,115}$');

/// 人格清单的运行时状态；同一时间只有一个启用项。
class PersonaCatalog {
  PersonaCatalog({required this.store});

  final PersonaStore store;

  List<Persona> _items = List.of(builtinPersonas);
  String? _activeId = defaultPersonaId;
  String? _problem;
  Set<String> _unreadableKeys = const {};

  /// 当前可用的人格：内置人格在前，自定义人格按标识排序在后。
  List<Persona> get items => List.unmodifiable(_items);

  /// 当前启用的标识；用户主动停用时为 `null`。
  String? get activeId => _activeId;

  /// 当前启用的人格；停用或标识已经不在清单里时为空。
  Persona? get active => _find(_activeId);

  /// 上一次读取时跳过的行数说明；没有跳过时为空。
  ///
  /// 这时 [items] 仍是内置人格加上读得出来的自定义人格，界面据此说明并给出重新
  /// 导入或重置的入口；不因为一行坏数据换掉整份清单。
  String? get problem => _problem;

  /// 从设置重读人格清单与启用项，供启动、整库恢复、清空和切换空间使用。
  ///
  /// 只读：没有写过设置时只用内置人格与默认启用项，但不补写；读不出来的自定义
  /// 人格行跳过并记下 [problem]，内置人格与其它行照常可用。
  Future<void> load() async {
    final stored = await store.readAll(personaItemPrefix);
    final items = <Persona>[...builtinPersonas];
    final unreadable = <String>{};
    for (final entry in stored.entries) {
      final id = entry.key.substring(personaItemPrefix.length);
      final value = entry.value;
      final persona = value == null ? null : Persona.tryFromJson(value);
      if (persona == null ||
          persona.id != id ||
          isBuiltinPersonaId(id) ||
          !_personaItemIdPattern.hasMatch(id)) {
        unreadable.add(entry.key);
        continue;
      }
      items.add(persona);
    }
    _items = items;
    _unreadableKeys = unreadable;
    _setProblem(unreadable.length);
    _activeId = _find(_readActive(await store.read(personaActiveKey)))?.id;
  }

  /// 每一包只读启用键和它指向的条目，不读取其他自定义人格，也不改设置页状态。
  Future<Persona?> readActive() async {
    final id = _readActive(await store.read(personaActiveKey));
    if (id == null || !_personaItemIdPattern.hasMatch(id)) return null;
    if (isBuiltinPersonaId(id)) return _find(id);
    final item = Persona.tryFromJson(await store.read(personaItemKey(id)));
    return item?.id == id ? item : null;
  }

  Future<String?> loadActiveText() async => (await readActive())?.text;

  /// 切换当前启用的人格；传空表示停用。
  ///
  /// 未知标识直接拒绝，不把启用项留成指向不存在人格的状态。停用写入
  /// `{"id": null}` 这个明确值，与“没有这一行”区分开：后者按默认启用处理。
  Future<void> setActive(String? id) async {
    if (id != null && _find(id) == null) throw PersonaNotFound(id);
    await store.merge(personaActiveKey, {'id': id});
    _activeId = id;
  }

  /// 保存一份自定义人格；校验失败或尝试覆盖内置人格时抛出 [PersonaValidationException]。
  ///
  /// 只写这个人格对应的一行，别的自定义人格与启用项不受影响。写入时保留该行里
  /// 本版本不认识的成员（A3），换版本之后这些成员仍在。
  Future<void> save(Persona persona) async {
    final error = validatePersona(persona);
    if (error != null) throw PersonaValidationException(error);
    if (isBuiltinPersonaId(persona.id)) {
      throw const PersonaValidationException('内置人格不能修改，请另存为自定义人格');
    }
    final key = personaItemKey(persona.id);
    await store.merge(key, persona.toJson());
    // 这一行如果是上次读不出来的坏行，保存成功之后不再算坏行。
    if (_unreadableKeys.contains(key)) {
      _unreadableKeys = {..._unreadableKeys}..remove(key);
      _setProblem(_unreadableKeys.length);
    }
    final index = _items.indexWhere((item) => item.id == persona.id);
    if (index >= 0) {
      _items = [
        for (final item in _items)
          if (item.id == persona.id) persona else item,
      ];
    } else {
      _items = [..._items, persona];
    }
  }

  /// 删除一份自定义人格；内置人格不可删除。若当前正启用该人格，一并停用。
  ///
  /// 删除是按行软删设置：这一行留下 `deleted_at` 随同步传播，其它设备读到之后
  /// 也不再展示这份人格；本地立刻从清单里移除。
  Future<void> delete(String id) async {
    if (_find(id) == null) throw PersonaNotFound(id);
    if (isBuiltinPersonaId(id)) {
      throw const PersonaValidationException('内置人格不能删除');
    }
    await store.delete(personaItemKey(id));
    _items = [
      for (final item in _items)
        if (item.id != id) item,
    ];
    if (_activeId == id) {
      await store.merge(personaActiveKey, {'id': null});
      _activeId = null;
    }
  }

  /// 重置为四个内置人格并停用当前选择，用于从损坏配置恢复。
  ///
  /// 删掉设置里所有 `persona.item.` 行（包括读不出来的行），再写入明确的停用值；
  /// 内置人格不落库，所以这里不会把它们写进设置。
  Future<void> resetToBuiltins() async {
    final stored = await store.readAll(personaItemPrefix);
    for (final key in stored.keys) {
      await store.delete(key);
    }
    await store.merge(personaActiveKey, {'id': null});
    _items = List.of(builtinPersonas);
    _unreadableKeys = const {};
    _activeId = null;
    _problem = null;
  }

  /// 按读不出来的行数更新 [problem] 的说明。
  void _setProblem(int skipped) {
    _problem = skipped == 0
        ? null
        : '有 $skipped 条自定义人格设置读不出来，已跳过（内置人格不受影响）。'
              '可以重新导入，或重置为内置人格。';
  }

  /// 按 `persona.active` 一行推出当前启用项。
  ///
  /// 没有这一行时用只读默认值；`{"id": null}` 表示用户主动停用；标识指向已经删掉
  /// 或不存在的人格时视为停用，不悄悄换成默认人格；值不是对象或 `id` 类型不对时
  /// 按没有写入处理，回落到默认值（B15）。
  String? _readActive(Map<String, Object?>? row) {
    if (row == null || !row.containsKey('id')) return defaultPersonaId;
    final value = row['id'];
    if (value == null) return null;
    if (value is! String) return defaultPersonaId;
    final id = value.trim();
    if (id.isEmpty) return null;
    return id;
  }

  Persona? _find(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final item in _items) {
      if (item.id == id) return item;
    }
    return null;
  }
}

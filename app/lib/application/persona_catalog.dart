/// 人格清单与当前启用项：读写通过 [PersonaStore] 完成，不依赖具体数据层或连接。
///
/// `persona.items` 保存 JSON 列表，第一次运行时由 [PersonaCatalog.ensureInitialized]
/// 写入四个内置人格并默认启用内置“温和讲题”（ADR-0154 决定 2）；`persona.active`
/// 保存当前启用的标识，空串表示没有启用。
/// 整库备份包含 `app_meta`，恢复或清空之后重新读取就能拿到新状态。
///
/// 读取路径 [PersonaCatalog.load] 只读：每次回答前都会调它一次，写库会让一次
/// 上下文组装变成一次数据写入。清单内容坏了时保留上一次读到的人格，并把原因
/// 留在 [PersonaCatalog.problem]，不再静默换成内置人格。
library;

import '../domain/models/persona.dart';
import '../domain/rules/builtin_personas.dart';

/// 人格配置的读写口；生产环境由设置仓适配器接入，测试可换成内存实现。
abstract interface class PersonaStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

/// 人格列表的设置键。
const personaItemsKey = 'persona.items';

/// 当前启用的人格标识；没有启用人格时是空串或不写这一项。
const personaActiveKey = 'persona.active';

/// 人格清单的运行时状态；同一时间只有一个启用项。
class PersonaCatalog {
  PersonaCatalog({required this.store});

  final PersonaStore store;

  List<Persona> _items = List.of(builtinPersonas);
  String? _activeId;
  String? _problem;

  /// 当前可用的人格；没有任何配置时退回内置人格。
  List<Persona> get items => List.unmodifiable(_items);

  /// 当前启用的标识；没有启用时为 `null`。
  String? get activeId => _activeId;

  /// 当前启用的人格；没有启用或标识已经不在清单里时为空。
  Persona? get active => _find(_activeId);

  /// 上一次读取读不出人格清单的原因；读取成功时为空。
  ///
  /// 这时 [items] 仍是上一次读到的人格，[active] 为空：提示词不会带上一个
  /// 用户没有启用的人格，界面据此说明并给出重新导入或重置的入口。
  String? get problem => _problem;

  /// 第一次运行时把内置人格写进 `app_meta`；由应用装配在启动时调用。
  ///
  /// 只在第一次写入清单时启用 [defaultPersonaId]（内置“温和讲题”）；已经有清单
  /// 的设备不替用户改动当前选择。
  ///
  /// 写入只发生在这一处显式初始化里，读取路径不写库。
  Future<void> ensureInitialized() async {
    final raw = await store.read(personaItemsKey);
    if (raw == null || raw.trim().isEmpty) {
      await store.write(personaItemsKey, encodePersonaItems(builtinPersonas));
      final active = await store.read(personaActiveKey);
      if (active == null || active.trim().isEmpty) {
        await store.write(personaActiveKey, defaultPersonaId);
      }
    }
    await load();
  }

  /// 从 `app_meta` 重读人格列表与启用项；恢复、清空、切换或每次回答之前调用。
  ///
  /// 只读：没有写过配置时用内置人格，但不补写；内容读不出来时保留上一次读到
  /// 的人格并记下 [problem]，不换成内置人格。
  Future<void> load() async {
    final rawItems = await store.read(personaItemsKey);
    final configured = rawItems != null && rawItems.trim().isNotEmpty;
    final parsed = configured ? decodePersonaItems(rawItems) : null;
    if (configured && parsed == null) {
      _problem =
          '人格清单读不出来（$personaItemsKey），已保留上一次读到的人格。'
          '可以重置为内置人格，或重新导入一份人格配置。';
      _activeId = null;
      return;
    }
    _problem = null;
    _items = parsed == null || parsed.isEmpty
        ? List.of(builtinPersonas)
        : parsed;
    final rawActive = await store.read(personaActiveKey);
    _activeId = _find(
      rawActive == null || rawActive.trim().isEmpty ? null : rawActive.trim(),
    )?.id;
  }

  /// 每次回答前只读刷新当前启用的人格正文；没有启用或损坏时返回空。
  Future<String?> loadActiveText() async {
    await load();
    return active?.text;
  }

  /// 切换当前启用的人格；传空表示停用。
  ///
  /// 未知标识直接拒绝，不把启用项留成指向不存在人格的状态。
  Future<void> setActive(String? id) async {
    if (id != null && _find(id) == null) throw PersonaNotFound(id);
    await store.write(personaActiveKey, id ?? '');
    _activeId = id;
  }

  /// 保存一份自定义人格；校验失败或尝试覆盖内置人格时抛出 [PersonaValidationException]。
  ///
  /// 写入之后立刻可在人格页看到，但不形成数据提交。
  Future<void> save(Persona persona) async {
    final error = validatePersona(persona);
    if (error != null) throw PersonaValidationException(error);
    if (isBuiltinPersonaId(persona.id)) {
      throw const PersonaValidationException('内置人格不能修改，请另存为自定义人格');
    }
    final index = _items.indexWhere((item) => item.id == persona.id);
    final next = List<Persona>.of(_items);
    if (index >= 0) {
      next[index] = persona;
    } else {
      next.add(persona);
    }
    await store.write(personaItemsKey, encodePersonaItems(next));
    _items = next;
    _problem = null;
    if (_activeId != null && _find(_activeId) == null) _activeId = null;
  }

  /// 删除一份自定义人格；内置人格不可删除。若当前正启用该人格，一并停用。
  Future<void> delete(String id) async {
    if (_find(id) == null) throw PersonaNotFound(id);
    if (isBuiltinPersonaId(id)) {
      throw const PersonaValidationException('内置人格不能删除');
    }
    final next = [
      for (final item in _items)
        if (item.id != id) item,
    ];
    await store.write(personaItemsKey, encodePersonaItems(next));
    _items = next;
    if (_activeId == id) {
      await store.write(personaActiveKey, '');
      _activeId = null;
    }
  }

  /// 重置为四个内置人格并停用当前选择，用于从损坏配置恢复。
  Future<void> resetToBuiltins() async {
    final next = List<Persona>.of(builtinPersonas);
    await store.write(personaItemsKey, encodePersonaItems(next));
    await store.write(personaActiveKey, '');
    _items = next;
    _activeId = null;
    _problem = null;
  }

  Persona? _find(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final item in _items) {
      if (item.id == id) return item;
    }
    return null;
  }
}

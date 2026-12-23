import 'dart:convert';

import '../../domain/rules/time_format.dart';
import 'drift/tables.dart' show syncedTableNames;
import 'sql.dart';
import 'write_transactions.dart';

typedef _Row = Map<String, Object?>;
typedef _Key = (String, String);

/// 一次操作的前后像集合，供撤销回执统一使用（清单 B14）。
///
/// 业务写入前用 [capture] 记下受影响的行，新建行用 [created]；写入之后再调用
/// [encode] 读取写后快照。除主体行本身，还会自动带上以它为主体的活跃 `link`
/// 行，因此改标签、换来源、关联材料页也能一起撤销。
class UndoChanges {
  UndoChanges(this._txn);

  final WriteTransaction _txn;
  final _before = <_Key, _Row?>{};

  /// 父行被软删时跟着一起删的子行，用于撤销时核对新增引用。
  static const Map<String, (String, String)> _children = {
    'material': ('material_page', 'material_id'),
    'question': ('attempt', 'question_id'),
    'attempt': ('conversation', 'attempt_id'),
    'conversation': ('message', 'conversation_id'),
  };

  // SQLite 业务行只包含标量，空值与缺列必须区分。
  static bool _sameColumns(_Row a, _Row b) =>
      a.length == b.length && a.keys.every(b.containsKey);

  // 同步回写会把同一时刻规范成不同的合法 ISO-8601 文本（例如 UTC 的 Z 与
  // 本机时区的 +08:00），时间列按实际时刻比较，不能因文本写法不同把刚完成的
  // 提交误判成已被其他操作修改。业务列仍按值逐一比较。
  static bool _sameValue(String key, Object? a, Object? b) {
    if (a == b) return true;
    if (key.endsWith('_at') && a is String && b is String) {
      return sameStoredInstant(a, b);
    }
    return false;
  }

  static bool _sameRow(_Row? a, _Row? b, {bool ignoreUpdatedAt = false}) =>
      identical(a, b) ||
      (a != null &&
          b != null &&
          b.keys.every(a.containsKey) &&
          b.keys.every(
            (key) =>
                (ignoreUpdatedAt && key == 'updated_at') ||
                _sameValue(key, a[key], b[key]),
          ));

  Future<_Row?> _read(String table, String id) async => (await selectRows(
    _txn.executor,
    table,
    where: 'id = ?',
    whereArgs: [id],
  )).singleOrNull;

  /// 写前记录一行与它现有的活跃关联。
  Future<void> capture(String table, String id, {Set<String>? only}) async {
    final key = (table, id);
    _before[key] = _restrict(await _read(table, id), only);
    for (final row in await selectRows(
      _txn.executor,
      'link',
      where: 'source_table = ? AND source_id = ?',
      whereArgs: [table, id],
    )) {
      _before[('link', row['id'] as String)] = row;
    }
  }

  /// 只保留受影响的列，级联删除时不必把整页正文塞进回执（B14）。
  static _Row? _restrict(_Row? row, Set<String>? only) {
    if (row == null || only == null) return row;
    return {
      for (final entry in row.entries)
        if (entry.key == 'id' ||
            entry.key == 'updated_at' ||
            only.contains(entry.key))
          entry.key: entry.value,
    };
  }

  /// 本次操作新建的行：写后快照有值，前像为空。
  void created(String table, String id) => _before[(table, id)] = null;

  /// 标记一行与它新建的全部子行为“本次新建”，撤销时一起软删。
  Future<void> createdTree(String table, String id) async {
    created(table, id);
    final child = _children[table];
    if (child == null) return;
    final rows = await selectRows(
      _txn.executor,
      child.$1,
      columns: ['id'],
      where: '${child.$2} = ?',
      whereArgs: [id],
    );
    for (final row in rows) {
      await createdTree(child.$1, row['id'] as String);
    }
  }

  /// 写前记录一行及其沿归属链级联的全部子行。
  ///
  /// 删除材料、题目或讨论会按同一个删除时间级联子行；撤销要一起恢复它们，
  /// 因此这里按 `_children` 递归记录。
  Future<void> captureTree(String table, String id, {Set<String>? only}) async {
    await capture(table, id, only: only);
    final child = _children[table];
    if (child == null) return;
    final rows = await selectRows(
      _txn.executor,
      child.$1,
      columns: ['id'],
      where: '${child.$2} = ?',
      whereArgs: [id],
    );
    for (final row in rows) {
      await captureTree(child.$1, row['id'] as String, only: only);
    }
  }

  Future<String> encode() async {
    // 写后新增的关联行：以 before=null 记入，撤销时软删。
    for (final key in _before.keys.toList()) {
      if (key.$1 == 'link') continue;
      final links = await selectRows(
        _txn.executor,
        'link',
        where: 'source_table = ? AND source_id = ?',
        whereArgs: [key.$1, key.$2],
      );
      for (final row in links) {
        _before.putIfAbsent(('link', row['id'] as String), () => null);
      }
    }
    final changes = <_Row>[];
    for (final entry in _before.entries) {
      final key = entry.key;
      final after = _restrict(
        await _read(key.$1, key.$2),
        entry.value?.keys.toSet(),
      );
      if (_sameRow(entry.value, after)) continue;
      if (after == null) throw StateError('撤销快照缺少写后记录');
      changes.add({
        'table': key.$1,
        'id': key.$2,
        'before': entry.value,
        'after': after,
        'references': (await _references(_txn, key)).toList(),
      });
    }
    return jsonEncode({'version': 2, 'changes': changes});
  }

  /// 全部校验通过后才逆序恢复。返回冲突对象时事务内尚未执行任何写入。
  static Future<List<({String table, int? pageNo})>> restore(
    WriteTransaction txn,
    Object? changes,
  ) async {
    if (changes is! List || changes.isEmpty) throw const FormatException();
    final before = <_Key, _Row?>{};
    final conflicts = <({String table, int? pageNo})>[];
    final allowed = {...syncedTableNames, 'link'};
    for (final change in changes) {
      if (change is! _Row) throw const FormatException();
      final table = change['table'];
      final id = change['id'];
      final current = change['before'];
      final after = change['after'];
      final refs = change['references'];
      if (table is! String ||
          !allowed.contains(table) ||
          id is! String ||
          after is! _Row ||
          after['id'] != id ||
          refs is! List ||
          refs.any((value) => value is! String) ||
          (current != null &&
              (current is! _Row ||
                  current['id'] != id ||
                  !_sameColumns(current, after)))) {
        throw const FormatException();
      }
      final key = (table, id);
      if (before.containsKey(key)) throw const FormatException();
      before[key] = current as _Row?;
      final row = (await selectRows(
        txn.executor,
        table,
        where: 'id = ?',
        whereArgs: [id],
      )).singleOrNull;
      final unchanged = _sameRow(
        row,
        after,
        ignoreUpdatedAt: table == 'message',
      );
      final extra = (await _references(
        txn,
        key,
      )).difference(refs.cast<String>().toSet());
      if (!unchanged || extra.isNotEmpty) {
        // 更正回执只记录被修改的列，页码优先取自刚才核对的当前行。
        final page = row?['page_no'] ?? after['page_no'];
        conflicts.add((table: table, pageNo: page is int ? page : null));
      }
    }
    if (conflicts.isNotEmpty) return conflicts;
    for (final key in before.keys.toList().reversed) {
      final current = before[key];
      if (current == null) {
        await txn.softDeleteValues(key.$1, key.$2);
        txn.touchTable(key.$1);
      } else {
        final values = {...current}
          ..remove('id')
          ..remove('updated_at');
        await txn.updateValues(key.$1, key.$2, values);
        txn.touchTable(key.$1);
      }
    }
    return const [];
  }

  static Future<Set<String>> _references(WriteTransaction txn, _Key key) async {
    final refs = <String>{};
    final child = _children[key.$1];
    if (child != null) {
      final rows = await selectRows(
        txn.executor,
        child.$1,
        columns: ['id'],
        where: '${child.$2} = ?',
        whereArgs: [key.$2],
      );
      for (final row in rows) {
        refs.add('${child.$1}/${row['id']}');
      }
    }
    if (key.$1 != 'link') {
      final links = await selectRows(
        txn.executor,
        'link',
        columns: ['id'],
        where: 'source_table = ? AND source_id = ? AND deleted_at IS NULL',
        whereArgs: [key.$1, key.$2],
      );
      for (final row in links) {
        refs.add('link/${row['id']}');
      }
    }
    return refs;
  }
}

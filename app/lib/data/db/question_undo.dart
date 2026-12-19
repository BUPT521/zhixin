import 'dart:convert';

import '../../domain/rules/time_format.dart';
import '../../domain/rules/uuid_v5.dart';
import 'sql.dart';
import 'write_transactions.dart';

typedef _Row = Map<String, Object?>;
typedef _Key = (String, String);

/// 只在建题或提交作答的写事务内使用。标签和关联有确定的主键，
/// 写入前需区分新建、复用与恢复软删除三种情况。
class QuestionUndo {
  QuestionUndo(this._txn);

  final WriteTransaction _txn;
  final _before = <_Key, _Row?>{};

  static const _tables = {
    'question',
    'attempt',
    'knowledge_tag',
    'question_tag',
    'message',
    'plan_item',
    'study_log',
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

  static bool _sameRow(_Row? a, _Row? b) =>
      identical(a, b) ||
      (a != null &&
          b != null &&
          _sameColumns(a, b) &&
          a.keys.every((key) => _sameValue(key, a[key], b[key])));

  Future<_Row?> _read(_Key key) async => (await selectRows(
    _txn.executor,
    key.$1,
    where: 'id = ?',
    whereArgs: [key.$2],
  )).singleOrNull;

  Future<void> capture({
    required String questionId,
    String? attemptId,
    String? messageId,
    String? goalId,
    List<String>? tagNames,
  }) async {
    final keys = <_Key>{
      ('question', questionId),
      if (attemptId != null) ('attempt', attemptId),
      if (messageId != null) ('message', messageId),
    };
    if (tagNames != null) {
      final tagIds = {
        for (final name in tagNames)
          if (name.trim().isNotEmpty)
            knowledgeTagId(
              goalId: goalId,
              normalizedName: normalizeKnowledgeTagName(name.trim()),
            ),
      };
      for (final id in tagIds) {
        keys.add(('knowledge_tag', id));
        keys.add((
          'question_tag',
          questionTagId(questionId: questionId, tagId: id),
        ));
      }
      final links = await selectRows(
        _txn.executor,
        'question_tag',
        where: 'question_id = ? AND deleted_at IS NULL',
        whereArgs: [questionId],
      );
      for (final link in links) {
        keys.add(('question_tag', link['id'] as String));
      }
    }
    for (final key in keys) {
      _before[key] = await _read(key);
    }
  }

  /// 保留原行，按主键迁移关联，撤销时逐行检查后续编辑。
  Future<void> moveReferences(
    String source,
    String target, {
    String? redundantDraft,
  }) async {
    for (final table in ['attempt', 'message', 'plan_item', 'study_log']) {
      final rows = await selectRows(
        _txn.executor,
        table,
        where: 'question_id = ? AND deleted_at IS NULL',
        whereArgs: [source],
      );
      for (final row in rows) {
        final id = row['id'] as String;
        _before[(table, id)] = row;
        if (table == 'attempt' && id == redundantDraft) {
          await _txn.softDeleteValues(table, id);
        } else {
          await _txn.updateValues(table, id, {'question_id': target});
        }
      }
    }
  }

  /// 仅用于新题随附的第一份草稿，主键由作答仓库分配。
  void createdAttempt(String id) => _before[('attempt', id)] = null;

  // 记录当时已有的引用，避免将此前的求助消息误判为后续写入。
  Future<Set<String>> _references(_Key key) async {
    final sources = switch (key.$1) {
      'question' => const [
        ('attempt', 'question_id'),
        ('message', 'question_id'),
        ('plan_item', 'question_id'),
        ('study_log', 'question_id'),
        ('question_tag', 'question_id'),
      ],
      'attempt' => const [
        ('message', 'attempt_id'),
        ('attempt', 'redo_of_attempt_id'),
      ],
      'knowledge_tag' => const [('question_tag', 'tag_id')],
      _ => const <(String, String)>[],
    };
    final refs = <String>{};
    for (final (table, column) in sources) {
      final rows = await selectRows(
        _txn.executor,
        table,
        columns: ['id'],
        where: '$column = ? AND deleted_at IS NULL',
        whereArgs: [key.$2],
      );
      for (final row in rows) {
        refs.add('$table/${row['id']}');
      }
    }
    return refs;
  }

  Future<String> encode() async {
    final changes = <_Row>[];
    for (final entry in _before.entries) {
      final key = entry.key;
      final after = await _read(key);
      if (_sameRow(entry.value, after)) continue;
      if (after == null) throw StateError('撤销快照缺少写后记录');
      changes.add({
        'table': key.$1,
        'id': key.$2,
        'before': entry.value,
        'after': after,
        'references': (await _references(key)).toList(),
      });
    }
    return jsonEncode({'version': 2, 'changes': changes});
  }

  /// 全部校验通过后才逆序恢复。返回冲突对象时事务内尚未执行任何写入。
  Future<List<String>> restore(Object? changes) async {
    if (changes is! List || changes.isEmpty) throw const FormatException();
    final conflicts = <String>[];
    for (final change in changes) {
      if (change is! _Row) throw const FormatException();
      final table = change['table'];
      final id = change['id'];
      final before = change['before'];
      final after = change['after'];
      final refs = change['references'];
      if (table is! String ||
          !_tables.contains(table) ||
          id is! String ||
          after is! _Row ||
          after['id'] != id ||
          refs is! List ||
          refs.any((value) => value is! String) ||
          (before != null &&
              (before is! _Row ||
                  before['id'] != id ||
                  !_sameColumns(before, after)))) {
        throw const FormatException();
      }
      final key = (table, id);
      if (_before.containsKey(key)) throw const FormatException();
      _before[key] = before as _Row?;
      if (!_sameRow(await _read(key), after) ||
          (await _references(key))
              .difference(refs.cast<String>().toSet())
              .isNotEmpty) {
        conflicts.add('$table/$id');
      }
    }
    if (conflicts.isNotEmpty) return conflicts;
    for (final key in _before.keys.toList().reversed) {
      final before = _before[key];
      if (before == null) {
        await _txn.softDeleteValues(key.$1, key.$2);
      } else {
        final values = {...before}
          ..remove('id')
          ..remove('updated_at');
        await _txn.updateValues(key.$1, key.$2, values);
      }
    }
    return const [];
  }
}

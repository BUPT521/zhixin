import 'dart:convert';

import '../../domain/models/reference_report.dart';
import '../db/drift/tables.dart'
    show localAuxiliaryTableNames, syncedTableNames;
import '../db/raw_executor.dart';
import '../db/sql.dart';

/// 导出前与恢复预检共用的引用检查（清单 B11、B23）。
///
/// 检查两件事，和拉取追平 head 之后跑的是同一套：
/// 1. `PRAGMA foreign_key_check` 报出的外键缺失；
/// 2. `link` 的 `source` 与 `target` 两端在库里是否存在。
///
/// 只收集问题、不修改数据，也不构成拒绝整包的理由。`link` 没有外键，两端又
/// 可能指向本机不认识的表，因此只检查本机认识的表：未知表按 A2 整行忽略。
Future<ReferenceReport> checkReferences(RawExecutor db) async {
  final issues = <ReferenceIssue>[];
  var total = 0;

  void add(ReferenceIssue issue) {
    total++;
    if (issues.length < ReferenceReport.maxListedIssues) issues.add(issue);
  }

  final foreignKeys = await db.rawQuery('PRAGMA foreign_key_check');
  for (final row in foreignKeys) {
    final table = row['table'];
    if (table is! String || table.isEmpty) continue;
    if (issues.length >= ReferenceReport.maxListedIssues) {
      // 报告已经列满：后面只计数，不再逐行查出主键。
      total++;
      continue;
    }
    final rows = await db.rawQuery(
      'SELECT id FROM ${quoteSqlName(table)} WHERE rowid = ? LIMIT 1',
      [row['rowid']],
    );
    final id = rows.isEmpty ? '${row['rowid']}' : '${rows.first['id']}';
    add(
      ReferenceIssue(
        kind: ReferenceIssueKind.foreignKey,
        table: table,
        id: id,
        detail: '外键引用的记录不存在',
      ),
    );
  }

  final knownTables = {...syncedTableNames, ...localAuxiliaryTableNames};
  final links = await db.rawQuery(
    'SELECT id, source_table, source_id, target_table, target_id '
    'FROM link WHERE deleted_at IS NULL',
  );
  // 表名 → 主键 → 指向它的关联端；同一批主键一次查完，避免逐条查库。
  final pending = <String, Map<String, List<({String linkId, String side})>>>{};
  for (final link in links) {
    final linkId = link['id'];
    if (linkId is! String) continue;
    for (final side in ['source', 'target']) {
      final table = link['${side}_table'];
      final id = link['${side}_id'];
      if (table is! String || id is! String) continue;
      if (!knownTables.contains(table)) continue;
      pending.putIfAbsent(table, () => {}).putIfAbsent(id, () => []).add((
        linkId: linkId,
        side: side,
      ));
    }
  }
  // 只有带 `id` 列的表才有主键可核对：`link` 两端实际都指向业务表，但清单
  // 说明用的本机辅助表里 `app_meta` 与 `sync_outbox` 没有这一列。
  for (final table in pending.keys.toList()) {
    final info = await db.rawQuery('PRAGMA table_info(${quoteSqlName(table)})');
    if (!info.any((column) => column['name'] == 'id')) pending.remove(table);
  }
  for (final entry in pending.entries) {
    final ids = entry.value.keys.toList(growable: false);
    final rows = await db.rawQuery(
      'SELECT id FROM ${quoteSqlName(entry.key)} '
      'WHERE id IN (SELECT value FROM json_each(?))',
      [jsonEncode(ids)],
    );
    final found = {for (final row in rows) row['id'] as String};
    for (final id in ids) {
      if (found.contains(id)) continue;
      for (final link in entry.value[id]!) {
        add(
          ReferenceIssue(
            kind: ReferenceIssueKind.link,
            table: 'link',
            id: link.linkId,
            detail: '${link.side} 端 ${entry.key}/$id 不存在',
          ),
        );
      }
    }
  }

  return ReferenceReport(
    issues: issues,
    total: total,
    truncated: total > issues.length,
  );
}

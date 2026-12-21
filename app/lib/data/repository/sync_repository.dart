import 'dart:convert';

import '../../domain/models/sync_conflict.dart';
import '../../domain/models/server_models.dart';
import '../db/drift/tables.dart'
    show localAuxiliaryTableNames, syncedTableNames;
import '../db/raw_executor.dart';
import '../db/sql.dart';
import '../db/write_transactions.dart';

import '../../domain/models/action_receipt.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';

/// 同步游标所在 `app_meta` 键（01 第 8 章、ADR-0125 决定第 3 条）。
const String syncLastSeqMetaKey = 'sync_last_seq';
const String syncGenerationMetaKey = 'sync_generation';
const String syncLastSyncedMetaKey = 'sync_last_synced_at';

/// 首次同步已经开始分批上传。首批成功但回执丢失时游标仍为 0，重启之后靠这个
/// 标记区分“其他设备已经写过云端”和“本机首推只完成了一部分”。
const String syncBaselinePushMetaKey = 'sync_baseline_push_started';

/// 同步冲突行隔离记录所在 `app_meta` 键（ADR-0158）。
const String syncConflictsMetaKey = 'sync_conflicts';

SyncConflictSummary _decodeConflicts(String? raw) {
  if (raw == null || raw.isEmpty) return const SyncConflictSummary();
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const SyncConflictSummary();
    final items =
        <SyncConflict>[
              for (final item in decoded['items'] as List? ?? const [])
                if (item is Map)
                  SyncConflict.fromJson(item.cast<String, Object?>()),
            ]
            .where(
              (item) =>
                  item.tableName.isNotEmpty &&
                  item.rowId.isNotEmpty &&
                  item.serverSeq > 0,
            )
            .toList(growable: false);
    return SyncConflictSummary(
      items: items,
      truncated: decoded['truncated'] == true,
    );
  } catch (_) {
    // 记录只用于查看与重试；本机键损坏时按没有记录处理，不阻塞同步状态。
    return const SyncConflictSummary();
  }
}

String _encodeConflicts(SyncConflictSummary summary) => jsonEncode({
  'truncated': summary.truncated,
  'items': [for (final item in summary.items) item.toJson()],
});

/// 约束类失败的面向用户说明；不是可以逐行隔离的约束错误时返回空。
String? _constraintReason(Object error) {
  if (isUniqueConstraintError(error)) return '唯一键与本机已有记录重复';
  final detail = sqliteConstraintDetail(error);
  if (detail == null) return null;
  final text = detail.toUpperCase();
  if (text.contains('NOT NULL')) return '缺少本机表要求的字段';
  if (text.contains('CHECK')) return '取值不符合本机表的检查约束';
  if (text.contains('FOREIGN KEY')) return '关联的记录在本机不存在';
  return '不符合本机表的约束';
}

/// 待推送的行与本地游标（01 `sync_outbox`、`app_meta`）。
///
/// 客户端只保存待推送行的主键队列：推送时按表依赖顺序读出当前整行，与服务端
/// `sync_row` 的行级 LWW 协议对齐；拉取时按 `(last_seq, generation)` 断点继续。
class SyncRepository {
  SyncRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  /// 待推送的行，按入队时间升序。
  Future<List<SyncOutboxEntry>> pending() async {
    final rows = await _db.selectGenerated((db) => db.listOutbox().get());
    return [
      for (final row in rows)
        SyncOutboxEntry(
          tableName: row.targetTable,
          rowId: row.rowId,
          queuedAt: requiredDateTime(row.queuedAt),
        ),
    ];
  }

  Future<bool> hasLocalRows() => _db.transaction((db) async {
    for (final table in syncedTableNames) {
      if ((await db.rawQuery('SELECT 1 FROM ${quoteSqlName(table)} LIMIT 1'))
          .isNotEmpty) {
        return true;
      }
    }
    return false;
  });

  // 分批首推前登记全部主键，第一批成功后即使进程退出，剩余行仍在队列中。
  Future<void> queueBaseline(void Function() check) => _tx.run((txn) async {
    check();
    if ((await _cursor(txn.executor)).generation != 0) {
      throw StateError('首次同步状态已变化');
    }
    for (final table in syncedTableNames) {
      await txn.executor.execute(
        'INSERT OR IGNORE INTO sync_outbox (table_name, row_id, queued_at) SELECT ?, id, ? FROM ${quoteSqlName(table)}',
        [table, txn.stamp],
      );
    }
    await txn.executor.writeGenerated(
      (db) => db.saveAppMetadata(syncBaselinePushMetaKey, '1', txn.stamp),
    );
    txn.touchTable('sync_outbox');
    txn.touchTable('app_meta');
    check();
  });

  Future<bool> baselinePushStarted() async =>
      await _db.selectGenerated(
        (db) => db.appMetaValue(syncBaselinePushMetaKey).getSingleOrNull(),
      ) ==
      '1';

  /// 待推送条数：在库里数，读取队列只用于真正推送时取行。
  Future<int> pendingCount() async =>
      await _db.selectGenerated((db) => db.outboxPendingCount().getSingle());

  /// 读取一行业务数据；行已被物理删除或不存在时返回空。
  Future<Map<String, Object?>?> rowPayload(String table, String rowId) async {
    if (!syncedTableNames.contains(table)) return null;
    final rows = await selectRows(
      _db,
      table,
      where: 'id = ?',
      whereArgs: [rowId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<({int lastSeq, int generation})> cursor() => _db.transaction(_cursor);

  /// 最近一次完整同步成功的时刻；只用于账号卡与账号管理页显示，
  /// 不属于同步业务行，也不参与 LWW 合并。
  Future<DateTime?> lastSyncedAt() async {
    final raw = await _db.selectGenerated(
      (db) => db.appMetaValue(syncLastSyncedMetaKey).getSingleOrNull(),
    );
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> markSynced(DateTime at) => _tx.run((txn) async {
    await txn.executor.writeGenerated(
      (db) => db.saveAppMetadata(
        syncLastSyncedMetaKey,
        at.toUtc().toIso8601String(),
        txn.stamp,
      ),
    );
    txn.touchTable('app_meta');
  });

  /// 本机隔离的冲突行；同步状态与冲突面板共用这一份读取。
  Future<SyncConflictSummary> conflicts() async {
    final raw = await _db.selectGenerated(
      (db) => db.appMetaValue(syncConflictsMetaKey).getSingleOrNull(),
    );
    return _decodeConflicts(raw);
  }

  /// 只清空隔离记录，不改游标，也不重新拉取。
  Future<void> clearConflicts() => _tx.run(_clearConflicts);

  /// 清空隔离记录并把游标回退到最早一条冲突之前。
  ///
  /// 返回是否真的回退了游标；没有记录时不改动库。本机业务行不改写，已经同步
  /// 过的后续行会在下一轮拉取时重新应用。
  Future<bool> retryConflicts() => _tx.run((txn) async {
    final summary = await _readConflicts(txn.executor);
    if (summary.items.isEmpty) return false;
    final current = await _cursor(txn.executor);
    final earliest = summary.earliestServerSeq!;
    final target = earliest > 0 ? earliest - 1 : 0;
    final seq = target < current.lastSeq ? target : current.lastSeq;
    await _clearConflicts(txn);
    if (seq == current.lastSeq) return false;
    await _save(txn, seq, current.generation);
    return true;
  });

  Future<SyncConflictSummary> _readConflicts(RawExecutor executor) async {
    final raw = await executor.selectGenerated(
      (db) => db.appMetaValue(syncConflictsMetaKey).getSingleOrNull(),
    );
    return _decodeConflicts(raw);
  }

  Future<void> _writeConflicts(
    WriteTransaction txn,
    SyncConflictSummary summary,
  ) async {
    if (summary.items.isEmpty) return _clearConflicts(txn);
    await txn.executor.writeGenerated(
      (db) => db.saveAppMetadata(
        syncConflictsMetaKey,
        _encodeConflicts(summary),
        txn.stamp,
      ),
    );
    txn.touchTable('app_meta');
  }

  Future<void> _clearConflicts(WriteTransaction txn) async {
    await txn.executor.execute('DELETE FROM app_meta WHERE key = ?', [
      syncConflictsMetaKey,
    ]);
    txn.touchTable('app_meta');
  }

  Future<({int lastSeq, int generation})> _cursor(RawExecutor db) async {
    Future<int> read(String key) async {
      final value = await db.selectGenerated(
        (q) => q.appMetaValue(key).getSingleOrNull(),
      );
      return value == null ? 0 : int.parse(value);
    }

    return (
      lastSeq: await read(syncLastSeqMetaKey),
      generation: await read(syncGenerationMetaKey),
    );
  }

  Future<void> _save(WriteTransaction txn, int seq, int generation) async {
    for (final entry in {
      syncLastSeqMetaKey: seq,
      syncGenerationMetaKey: generation,
    }.entries) {
      await txn.executor.writeGenerated(
        (q) => q.saveAppMetadata(entry.key, entry.value.toString(), txn.stamp),
      );
    }
    if (generation != 0) {
      await txn.executor.execute('DELETE FROM app_meta WHERE key = ?', [
        syncBaselinePushMetaKey,
      ]);
    }
    txn.touchTable('app_meta');
  }

  Future<bool> needsRebaseline() async =>
      await _db.selectGenerated(
        (db) => db.appMetaValue('sync_restore_pending').getSingleOrNull(),
      ) ==
      '1';

  Future<void> acceptCloud(int head, int generation) => _tx.run((txn) async {
    if (generation < 1 || head < 0) {
      throw const FormatException('无效的同步游标');
    }
    // 接收库应当是云端整库的落地结果；还留着待推记录说明调用路径错了，
    // 直接报错，别让新游标盖过尚未同步的本机修改。
    final pending = await txn.executor.rawQuery(
      'SELECT 1 FROM sync_outbox LIMIT 1',
    );
    if (pending.isNotEmpty) {
      throw StateError('接收库还有待推记录，不能登记云端游标');
    }
    await _clearConflicts(txn);
    await _save(txn, head, generation);
  });

  Future<void> markRestored() => _tx.run((txn) async {
    await txn.executor.execute('DELETE FROM sync_outbox');
    await txn.executor.execute('DELETE FROM action_receipt');
    await txn.executor.execute('DELETE FROM app_meta WHERE key = ?', [
      syncBaselinePushMetaKey,
    ]);
    await txn.executor.execute('DELETE FROM app_meta WHERE key = ?', [
      syncLastSyncedMetaKey,
    ]);
    txn.touchTable('sync_outbox');
    txn.touchTable('action_receipt');
    await _clearConflicts(txn);
    await _save(txn, 0, 0);
    await txn.executor.writeGenerated(
      (db) => db.saveAppMetadata('sync_restore_pending', '1', txn.stamp),
    );
  });

  Future<void> resetCursor() => _tx.run((txn) async {
    await txn.executor.execute('DELETE FROM app_meta WHERE key = ?', [
      syncBaselinePushMetaKey,
    ]);
    await txn.executor.execute('DELETE FROM app_meta WHERE key = ?', [
      syncLastSyncedMetaKey,
    ]);
    await _clearConflicts(txn);
    await _save(txn, 0, 0);
  });

  SyncPushRowInput _input(String table, Map<String, Object?> row) =>
      SyncPushRowInput(
        tableName: table,
        rowId: row['id'] as String,
        updatedAt: row['updated_at'] as String,
        deletedAt: row['deleted_at'] as String?,
        payload: row['deleted_at'] == null ? row : null,
      );

  Future<List<SyncPushRowInput>> snapshot({bool all = false}) =>
      _db.transaction((db) async {
        final rows = <SyncPushRowInput>[];
        for (final table in syncedTableNames) {
          final records = await selectRows(
            db,
            table,
            where: all
                ? null
                : 'id IN (SELECT row_id FROM sync_outbox WHERE table_name = ?)',
            whereArgs: all ? null : [table],
          );
          rows.addAll(records.map((row) => _input(table, row)));
        }
        return rows;
      });

  /// 只有当前行与发送时的快照相同时才出队，同一毫秒内再次编辑也会保留。
  Future<void> acknowledge(
    List<SyncPushRowInput> sent,
    ServerSyncPushResult result, {
    required int generation,
    required void Function() checkIdentity,
  }) => _tx.run((txn) async {
    if (result.generation != generation || result.rows.length != sent.length) {
      throw const FormatException('同步回执不完整');
    }
    final position = await _cursor(txn.executor);
    if (position.generation != 0 && position.generation != generation) {
      throw StateError('同步世代已变化');
    }
    var seq = position.lastSeq;
    for (var i = 0; i < sent.length; i++) {
      final row = sent[i], ack = result.rows[i];
      if (ack.tableName != row.tableName ||
          ack.rowId != row.rowId ||
          ack.serverSeq <= 0 ||
          ack.serverSeq > result.head) {
        throw const FormatException('同步回执行不匹配');
      }
      // 服务端保留旧行时，即使它位于已读游标之前，也要重新拉取。
      if (!ack.accepted && ack.serverSeq <= seq) seq = ack.serverSeq - 1;
      await _removeUnchanged(txn, row);
    }
    await _save(txn, seq, generation);
    checkIdentity();
  });

  Future<void> _removeUnchanged(
    WriteTransaction txn,
    SyncPushRowInput sent,
  ) async {
    if (!syncedTableNames.contains(sent.tableName)) {
      throw const FormatException('未知同步表');
    }
    final current = await selectRows(
      txn.executor,
      sent.tableName,
      where: 'id = ?',
      whereArgs: [sent.rowId],
    );
    if (current.isEmpty) {
      // 行已经不在本机（例如关联关系已删除或被清空）：对应的待推记录也
      // 不能留下，否则它会永远等待一个查不到的主键。
      await txn.executor.writeGenerated(
        (db) => db.removeOutboxEntry(sent.tableName, sent.rowId),
      );
      txn.touchTable('sync_outbox');
      return;
    }
    final row = current.single;
    if (row['updated_at'] != sent.updatedAt ||
        row['deleted_at'] != sent.deletedAt) {
      return;
    }
    final values = sent.payload;
    if (values != null &&
        (values.length != row.length ||
            values.entries.any((e) => row[e.key] != e.value))) {
      return;
    }
    await txn.executor.writeGenerated(
      (db) => db.removeOutboxEntry(sent.tableName, sent.rowId),
    );
    txn.touchTable('sync_outbox');
  }

  Future<void> finishRebaseline(
    List<SyncPushRowInput> sent,
    ServerSyncRebaselineResult result,
    void Function() checkIdentity,
  ) => _tx.run((txn) async {
    if (result.head != sent.length || result.generation <= 0) {
      throw const FormatException('无效的重建回执');
    }
    for (final row in sent) {
      await _removeUnchanged(txn, row);
    }
    await _save(txn, result.head, result.generation);
    await txn.executor.execute(
      "DELETE FROM app_meta WHERE key = 'sync_restore_pending'",
    );
    checkIdentity();
  });

  /// 同一事务写入远端页和游标，遇到本机待推送行时保留原游标。
  ///
  /// [prepare] 在同一事务里先落本页附件等前置数据：页内结构或协议错误时，
  /// 附件登记与整页一起回滚，游标停在原处；唯一键、CHECK 等本机约束错误只
  /// 隔离该行并记在 `app_meta`（ADR-0158），本页其余行与游标照常推进。
  ///
  /// 远端各行的服务端序号由最近一次写入决定，父行更新得晚就可能排在子行
  /// 后面，甚至落在下一页。外键检查因此在应用这一页时暂时关闭，页内其它
  /// 约束与整页原子性不变；外键由整份拉取完成后的行集合满足。
  Future<int> applyPage(
    ServerSyncPullResult page, {
    required int after,
    required int generation,
    required void Function() checkIdentity,
    Future<void> Function(RawExecutor txn)? prepare,
  }) => _db.withoutForeignKeys(
    () => _tx.run((txn) async {
      final current = await _cursor(txn.executor);
      if (current.lastSeq != after ||
          (current.generation != 0 && current.generation != generation) ||
          page.generation != generation ||
          page.resetRequired) {
        throw StateError('同步世代或游标已变化');
      }
      final schemas = <String, List<Map<String, Object?>>>{};
      if (prepare != null) await prepare(txn.executor);
      var seq = after;
      final conflicts = <SyncConflict>[];
      var conflictsTruncated = false;
      var conflictsLoaded = false;

      // 记录在第一次遇到约束错误时才读，整页没有冲突时不多一次往返。
      Future<void> recordConflict(SyncRowData row, String reason) async {
        if (!conflictsLoaded) {
          final existing = await _readConflicts(txn.executor);
          conflicts.addAll(existing.items);
          conflictsTruncated = existing.truncated;
          conflictsLoaded = true;
        }
        // 同一行同一次拉取重试时不重复累计，只刷新记录时间与原因。
        conflicts.removeWhere(
          (item) =>
              item.tableName == row.tableName &&
              item.rowId == row.rowId &&
              item.serverSeq == row.serverSeq,
        );
        conflicts.add(
          SyncConflict(
            tableName: row.tableName,
            rowId: row.rowId,
            serverSeq: row.serverSeq,
            reason: reason,
            recordedAt: txn.stamp,
          ),
        );
        while (conflicts.length > syncConflictLimit) {
          conflicts.removeAt(0);
          conflictsTruncated = true;
        }
      }

      var latestMs = txn.now.millisecondsSinceEpoch;
      for (final row in page.rows) {
        if (row.serverSeq <= seq ||
            row.serverSeq > page.head ||
            row.rowId.isEmpty) {
          throw const FormatException('无效的同步行');
        }
        for (final time in [row.updatedAt, ?row.deletedAt]) {
          final ms = requiredDateTime(time).millisecondsSinceEpoch;
          if (ms > latestMs) latestMs = ms;
        }
        // 本机不认识的表整行跳过但仍推进游标：1.0.0 之后真正做到“只加不改”，
        // 旧客户端不会因为新表或已删表的远端行整页失败。
        if (!syncedTableNames.contains(row.tableName)) {
          seq = row.serverSeq;
          continue;
        }
        final pending = await txn.executor.rawQuery(
          'SELECT 1 FROM sync_outbox WHERE table_name = ? AND row_id = ?',
          [row.tableName, row.rowId],
        );
        if (pending.isNotEmpty) throw StateError('同步期间本机记录已变化，请重试');
        final columns = schemas[row.tableName] ??= await txn.executor.rawQuery(
          'PRAGMA table_info(${quoteSqlName(row.tableName)})',
        );
        if (!row.isDeleted) {
          _validatePayload(row, columns);
        }
        try {
          await _apply(txn, row, columns);
        } catch (error, stack) {
          // 唯一键、CHECK 等约束错误只影响这一行：记下原因后跳过，游标照常
          // 推进；缺列、类型错误与坏载荷在进入这里之前已经整页拒绝。
          final reason = _constraintReason(error);
          if (reason == null) {
            Error.throwWithStackTrace(error, stack);
          }
          await recordConflict(row, reason);
        }
        seq = row.serverSeq;
      }
      // 未命中本机行的墓碑也要参与比较，避免慢时钟重建同一主键时输给墓碑。
      if (latestMs > txn.now.millisecondsSinceEpoch) {
        await txn.executor.execute(
          "UPDATE app_meta SET value = ? WHERE key = 'hlc_last_ms'",
          ['$latestMs'],
        );
      }
      if (page.hasMore
          ? (seq == after || seq >= page.head)
          : seq != page.head) {
        throw const FormatException('同步分页不完整');
      }
      // 拉取追平到 head 之后检查引用完整性（清单 B11）：外键缺失与关联断头
      // 记入同步冲突面板，不自动删除数据，也不阻断本次游标推进。
      if (!page.hasMore) {
        await _verifyReferences(txn, page.head, recordConflict);
      }
      if (conflicts.isNotEmpty) {
        await _writeConflicts(
          txn,
          SyncConflictSummary(items: conflicts, truncated: conflictsTruncated),
        );
      }
      await _save(txn, seq, generation);
      checkIdentity();
      return seq;
    }),
  );

  /// 追平 head 之后的引用完整性检查：外键与 `link` 两端。
  Future<void> _verifyReferences(
    WriteTransaction txn,
    int serverSeq,
    Future<void> Function(SyncRowData row, String reason) recordConflict,
  ) async {
    final stamp = txn.stamp;
    Future<void> missing(String table, String rowId) => recordConflict(
      SyncRowData(
        tableName: table,
        rowId: rowId,
        serverSeq: serverSeq,
        updatedAt: stamp,
      ),
      '引用的记录已不存在',
    );

    final foreignKeys = await txn.executor.rawQuery('PRAGMA foreign_key_check');
    for (final row in foreignKeys.take(20)) {
      final table = row['table'] as String? ?? 'unknown';
      final rowId = await txn.executor.rawQuery(
        'SELECT id FROM ${quoteSqlName(table)} WHERE rowid = ? LIMIT 1',
        [row['rowid']],
      );
      if (rowId.isEmpty) continue;
      await missing(table, rowId.first['id'] as String);
    }

    final links = await txn.executor.rawQuery(
      'SELECT id, source_table, source_id, target_table, target_id '
      'FROM link WHERE deleted_at IS NULL',
    );
    final pending = <(String, String, String)>{};
    for (final link in links) {
      for (final side in ['source', 'target']) {
        final table = link['${side}_table'] as String?;
        final id = link['${side}_id'] as String?;
        if (table == null || id == null) continue;
        if (!syncedTableNames.contains(table) &&
            !localAuxiliaryTableNames.contains(table)) {
          continue;
        }
        pending.add((link['id'] as String, table, id));
      }
    }
    if (pending.isEmpty) return;
    final byTable = <String, Map<String, List<String>>>{};
    for (final (linkId, table, id) in pending) {
      byTable
          .putIfAbsent(table, () => {})
          .putIfAbsent(id, () => [])
          .add(linkId);
    }
    for (final entry in byTable.entries) {
      final ids = entry.value.keys.toList(growable: false);
      final rows = await txn.executor.rawQuery(
        'SELECT id FROM ${quoteSqlName(entry.key)} '
        'WHERE id IN (SELECT value FROM json_each(?))',
        [jsonEncode(ids)],
      );
      final found = {for (final row in rows) row['id'] as String};
      for (final id in ids) {
        if (found.contains(id)) continue;
        for (final linkId in entry.value[id]!) {
          await missing('link', linkId);
        }
      }
    }
  }

  // 必需列必须存在且类型正确；未知键与带默认值的缺列按宽容读取处理（ADR-0154）。
  void _validatePayload(SyncRowData row, List<Map<String, Object?>> columns) {
    final data = row.payload;
    if (data == null) {
      throw const FormatException('同步行缺少业务载荷');
    }
    for (final column in columns) {
      final name = column['name'] as String;
      final value = data[name];
      final hasDefault = column['dflt_value'] != null;
      if (!data.containsKey(name)) {
        if (column['notnull'] == 1 && !hasDefault) {
          throw FormatException('同步行缺少必需字段：${row.tableName}.$name');
        }
        continue;
      }
      final valid = value == null
          ? column['notnull'] == 0
          : switch (column['type']) {
              'TEXT' => value is String,
              'INTEGER' => value is int,
              'REAL' => value is num && value.isFinite,
              _ => false,
            };
      if (!valid) {
        throw FormatException('同步字段与本机版本不符：${row.tableName}.$name');
      }
    }
    if (DateTime.tryParse(data['updated_at'] as String) == null) {
      throw const FormatException('同步行时间无效');
    }
  }

  Future<void> _apply(
    WriteTransaction txn,
    SyncRowData row,
    List<Map<String, Object?>> columns,
  ) async {
    final table = quoteSqlName(row.tableName);
    final updatedAt = formatDateTime(requiredDateTime(row.updatedAt));
    if (row.isDeleted) {
      final deletedAt = formatDateTime(requiredDateTime(row.deletedAt!));
      await txn.executor.execute(
        'UPDATE $table SET deleted_at = ?, updated_at = ? WHERE id = ?',
        [deletedAt, updatedAt, row.rowId],
      );
    } else {
      final data = row.payload;
      if (data == null ||
          data['id'] != row.rowId ||
          data['created_at'] is! String ||
          data['deleted_at'] != null) {
        throw const FormatException('同步行缺少主键或创建时间');
      }
      final known = {for (final column in columns) column['name'] as String};
      final fields = {
        for (final entry in data.entries)
          if (known.contains(entry.key)) entry.key: entry.value,
        'created_at': formatDateTime(
          requiredDateTime(data['created_at'] as String),
        ),
        'updated_at': updatedAt,
        'deleted_at': null,
      };
      final columnNames = fields.keys.map(quoteSqlName).toList();
      final updates = columnNames
          .where((c) => c != '"id"')
          .map((c) => '$c = excluded.$c');
      await txn.executor.execute(
        'INSERT INTO $table (${columnNames.join(",")}) VALUES (${List.filled(columnNames.length, "?").join(",")}) ON CONFLICT(id) DO UPDATE SET ${updates.join(",")}',
        fields.values.toList(),
      );
    }
    txn.touchRow(row.tableName, row.rowId);
  }
}

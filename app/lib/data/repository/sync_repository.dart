import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../domain/models/sync_conflict.dart';
import '../../domain/models/server_models.dart';
import '../asset_store.dart';
import '../attachment_store.dart' show AttachmentColumns;
import '../db/drift/tables.dart' show syncedTableNames;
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

typedef SyncDraft = ({String key, String label, String text, DateTime savedAt});
const _draftFields = {
  'material_page': ('材料页', 'content'),
  'attempt': ('作答', 'answer_text'),
  'question': ('题目', 'stem'),
  'memory': ('记忆', 'content'),
  'message': ('讨论', 'content'),
};
String _editKey(String table, String id) =>
    'sync_edit_${sha256.convert(utf8.encode(jsonEncode([table, id])))}';

/// 待推送的行与本地游标（01 `sync_outbox`、`app_meta`）。
///
/// 客户端只保存待推送行的主键队列：推送时按表依赖顺序读出当前整行，与服务端
/// `sync_row` 的行级 LWW 协议对齐；拉取时按 `(last_seq, generation)` 断点继续。
class SyncRepository {
  SyncRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);
  // 运行期表结构固定，按 SyncRepository 实例缓存 PRAGMA table_info，避免逐页重复查询。
  final _tableSchemas = <String, List<Map<String, Object?>>>{};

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
    final rows = await _rowsById(_db, table, [rowId]);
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

  Future<void> markSynced(DateTime at) =>
      _tx.run((txn) => _markSynced(txn, at));

  Future<void> _markSynced(WriteTransaction txn, DateTime at) async {
    await txn.executor.writeGenerated(
      (db) => db.saveAppMetadata(
        syncLastSyncedMetaKey,
        at.toUtc().toIso8601String(),
        txn.stamp,
      ),
    );
    txn.touchTable('app_meta');
  }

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
    await txn.executor.writeGenerated(
      (db) => db.deleteMetadata(syncConflictsMetaKey),
    );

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
      await txn.executor.writeGenerated(
        (db) => db.deleteMetadata(syncBaselinePushMetaKey),
      );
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
    final pending = await txn.executor.selectGenerated(
      (db) => db.anyPendingOutbox().get(),
    );

    if (pending.isNotEmpty) {
      throw StateError('接收库还有待推记录，不能登记云端游标');
    }
    await _clearConflicts(txn);
    await _save(txn, head, generation);
    await _markSynced(txn, txn.now);
  });

  Future<void> markRestored() => _tx.run((txn) async {
    await txn.executor.writeGenerated((db) => db.clearSyncAssets());
    await txn.executor.writeGenerated((db) => db.clearOutbox());
    await txn.executor.writeGenerated((db) => db.clearReceipts());
    await txn.executor.writeGenerated(
      (db) => db.deleteMetadata(syncBaselinePushMetaKey),
    );

    await txn.executor.writeGenerated(
      (db) => db.deleteMetadata(syncLastSyncedMetaKey),
    );

    txn.touchTable('sync_outbox');
    txn.touchTable('action_receipt');
    await _clearConflicts(txn);
    await _save(txn, 0, 0);
    await txn.executor.writeGenerated(
      (db) => db.saveAppMetadata('sync_restore_pending', '1', txn.stamp),
    );
  });

  Future<void> resetCursor() => _tx.run((txn) async {
    await txn.executor.writeGenerated((db) => db.clearSyncAssets());
    await txn.executor.writeGenerated(
      (db) => db.deleteMetadata(syncBaselinePushMetaKey),
    );

    await txn.executor.writeGenerated(
      (db) => db.deleteMetadata(syncLastSyncedMetaKey),
    );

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

  Future<List<Map<String, Object?>>> _columns(
    RawExecutor db,
    String table,
  ) async => _tableSchemas[table] ??= await db.rawQuery(
    'PRAGMA table_info(${quoteSqlName(table)})',
  );

  /// 只在计划中保留依赖和版本，正文在发送前按主键分批读取。
  Future<List<SyncPushRowInput>> pushPlan() => snapshot(planOnly: true);

  Future<List<SyncPushRowInput>> snapshot({
    bool all = false,
    bool planOnly = false,
  }) => _db.transaction((db) async {
    final rows = <SyncPushRowInput>[];
    if (planOnly &&
        !all &&
        await db.selectGenerated(
              (q) => q.anyPendingOutbox().getSingleOrNull(),
            ) ==
            null) {
      return rows;
    }
    for (final table in syncedTableNames) {
      final columns = !planOnly
          ? null
          : (await _columns(db, table))
                .map((c) => c['name'] as String)
                .where(
                  (name) =>
                      name == 'id' ||
                      name == 'updated_at' ||
                      name == 'deleted_at' ||
                      name.endsWith('_id') ||
                      name.endsWith('_table') ||
                      AttachmentColumns.isReference(name),
                )
                .toList();
      final records = await selectRows(
        db,
        table,
        columns: columns,
        where: all
            ? null
            : 'id IN (SELECT row_id FROM sync_outbox WHERE table_name = ?)',
        whereArgs: all ? null : [table],
      );
      rows.addAll(records.map((row) => _input(table, row)));
    }
    return rows;
  });

  Future<List<SyncPushRowInput>> readPlanned(List<SyncPushRowInput> plan) =>
      _db.transaction((db) async {
        final groups = <String, Map<String, SyncPushRowInput>>{};
        for (final row in plan) {
          (groups[row.tableName] ??= {})[row.rowId] = row;
        }
        final result = <SyncPushRowInput>[];
        for (final entry in groups.entries) {
          if (!syncedTableNames.contains(entry.key)) {
            throw const FormatException('未知同步表');
          }
          final rows = await _rowsById(
            db,
            entry.key,
            entry.value.keys,
            pendingOnly: true,
          );
          for (final row in rows) {
            final previous = entry.value[row['id']]!;
            if (previous.updatedAt != row['updated_at'] ||
                previous.deletedAt != row['deleted_at'] ||
                (previous.payload?.entries.any((e) => row[e.key] != e.value) ??
                    false)) {
              throw StateError('同步期间本机记录已变化，请重试');
            }
            result.add(_input(entry.key, row));
          }
        }
        return result;
      });

  Stream<SyncPushRowInput> auditRows() async* {
    for (final table in syncedTableNames) {
      String? last;
      while (true) {
        final page = await selectRows(
          _db,
          table,
          where: last == null ? null : 'id > ?',
          whereArgs: last == null ? null : [last],
          orderBy: 'id',
          limit: 64,
        );
        for (final row in page) {
          yield _input(table, row);
        }
        if (page.length < 64) break;
        last = page.last['id'] as String;
      }
    }
  }

  Future<List<Map<String, Object?>>> _rowsById(
    RawExecutor db,
    String table,
    Iterable<String> ids, {
    bool pendingOnly = false,
  }) => selectRows(
    db,
    table,
    where:
        'id IN (SELECT value FROM json_each(?))'
        '${pendingOnly ? " AND id IN (SELECT row_id FROM sync_outbox WHERE table_name = ?)" : ""}',
    whereArgs: [jsonEncode(ids.toList()), if (pendingOnly) table],
  );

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
      final field = _draftFields[row.tableName];
      // 只标记本机实际发过的正文。回执丢失后重发的同一版本要与拉回的内容比较。
      if (field != null &&
          row.payload != null &&
          (!ack.accepted || row.updatedAt != row.payload!['created_at'])) {
        await txn.executor.writeGenerated(
          (db) => db.saveAppMetadata(
            _editKey(row.tableName, row.rowId),
            row.updatedAt,
            txn.stamp,
          ),
        );
      }
    }
    await _removeUnchangedBatch(txn, sent);
    await _save(txn, seq, generation);
    checkIdentity();
  });

  Future<void> _removeUnchangedBatch(
    WriteTransaction txn,
    List<SyncPushRowInput> sent,
  ) async {
    if (sent.isEmpty) return;
    final byTable = <String, List<SyncPushRowInput>>{};
    for (final item in sent) {
      if (!syncedTableNames.contains(item.tableName)) {
        throw const FormatException('未知同步表');
      }
      byTable.putIfAbsent(item.tableName, () => []).add(item);
    }
    var removedAny = false;
    for (final entry in byTable.entries) {
      final table = entry.key;
      final items = entry.value;
      final ids = {for (final item in items) item.rowId}
          .toList(growable: false);
      final currentById = <String, Map<String, Object?>>{};
      const chunkSize = 500;
      for (var start = 0; start < ids.length; start += chunkSize) {
        final end = (start + chunkSize).clamp(0, ids.length);
        final rows = await _rowsById(
          txn.executor,
          table,
          ids.sublist(start, end),
        );
        for (final row in rows) {
          currentById[row['id'] as String] = row;
        }
      }
      final toRemove = <String>{};
      for (final item in items) {
        final row = currentById[item.rowId];
        if (row == null) {
          // 行已经不在本机（例如关联关系已删除或被清空）：对应的待推记录也不能留下。
          toRemove.add(item.rowId);
          continue;
        }
        if (row['updated_at'] != item.updatedAt ||
            row['deleted_at'] != item.deletedAt) {
          continue;
        }
        final values = item.payload;
        if (values != null &&
            (values.length != row.length ||
                values.entries.any((e) => row[e.key] != e.value))) {
          continue;
        }
        toRemove.add(item.rowId);
      }
      if (toRemove.isEmpty) continue;
      final removeIds = toRemove.toList(growable: false);
      for (var start = 0; start < removeIds.length; start += chunkSize) {
        final end = (start + chunkSize).clamp(0, removeIds.length);
        await txn.executor.writeGenerated(
          (db) => db.removeSyncKeys(
            table,
            jsonEncode(removeIds.sublist(start, end)),
          ),
        );
      }
      removedAny = true;
    }
    if (removedAny) txn.touchTable('sync_outbox');
  }

  Future<void> finishRebaseline(
    List<SyncPushRowInput> sent,
    ServerSyncRebaselineResult result,
    void Function() checkIdentity,
  ) => _tx.run((txn) async {
    if (result.head != sent.length || result.generation <= 0) {
      throw const FormatException('无效的重建回执');
    }
    await _removeUnchangedBatch(txn, sent);
    await _save(txn, result.head, result.generation);
    await txn.executor.writeGenerated(
      (db) => db.deleteMetadata('sync_restore_pending'),
    );

    checkIdentity();
  });

  Future<Set<String>> pendingAssets() async =>
      (await _db.selectGenerated((db) => db.pendingSyncAssets().get()))
          .where(AssetStore.isHash)
          .toSet();

  Future<void> queueAsset(String hash, void Function() check) =>
      _tx.run((txn) async {
        await txn.executor.writeGenerated(
          (db) => db.queueSyncAssets(txn.stamp, jsonEncode([hash])),
        );
        txn.touchTable('app_meta');
        check();
      });

  Future<void> finishAsset(String hash, void Function() check) =>
      _tx.run((txn) async {
        await txn.executor.writeGenerated(
          (db) => db.deleteMetadata('sync_asset_$hash'),
        );
        txn.touchTable('app_meta');
        check();
      });

  /// 同一事务写入远端页、待核对的附件和游标（ADR-0174）。整页回滚时不会
  /// 留下附件任务，隔离的冲突行也不会触发下载。
  ///
  /// 远端各行的服务端序号由最近一次写入决定，父行更新得晚就可能排在子行
  /// 后面，甚至落在下一页。外键检查因此在应用这一页时暂时关闭，页内其它
  /// 约束与整页原子性不变；外键由整份拉取完成后的行集合满足。
  Future<int> applyPage(
    ServerSyncPullResult page, {
    required int after,
    required int generation,
    required void Function() checkIdentity,
    Map<int, (String, String, String, String?)> echoes = const {},
  }) => _db.withoutForeignKeys(
    () => _tx.run((txn) async {
      final current = await _cursor(txn.executor);
      if (current.lastSeq != after ||
          (current.generation != 0 && current.generation != generation) ||
          page.generation != generation ||
          page.resetRequired) {
        throw StateError('同步世代或游标已变化');
      }
      final references = <String>{};
      final applied = <SyncRowData>[];
      var seq = after;
      final conflicts = <SyncConflict>[];
      var conflictsTruncated = false;
      var conflictsLoaded = false;
      // 整页一次性查询与待推队列重叠的主键，避免逐行往返 SQLite。
      final pendingKeys = <(String, String)>{};
      if (page.rows.isNotEmpty) {
        final pairs = [
          for (final row in page.rows) [row.tableName, row.rowId],
        ];
        final overlaps = await txn.executor.selectGenerated(
          (db) => db.pendingSyncKeys(jsonEncode(pairs)).get(),
        );
        for (final row in overlaps) {
          pendingKeys.add((row.tableName, row.rowId));
        }
      }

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
        if (!syncedTableNames.contains(row.tableName)) {
          throw FormatException('未知同步表：${row.tableName}');
        }
        final columns = await _columns(txn.executor, row.tableName);
        if (!row.isDeleted) {
          _validatePayload(row, columns);
        }
        // 回执确认的旧版本不再写回。推送期间的再次编辑仍在队列，不能阻断同页的其他记录。
        final echo = echoes[row.serverSeq];
        if (echo != null &&
            echo.$1 == row.tableName &&
            echo.$2 == row.rowId &&
            sameStoredInstant(echo.$3, row.updatedAt) &&
            sameStoredInstant(echo.$4, row.deletedAt)) {
          seq = row.serverSeq;
          continue;
        }
        if (pendingKeys.contains((row.tableName, row.rowId))) {
          throw StateError('同步期间本机记录已变化，请重试');
        }
        try {
          await _apply(txn, row);
        } catch (error, stack) {
          // 唯一键、CHECK 等约束错误只影响这一行：记下原因后跳过，游标照常
          // 推进；缺列、类型错误与坏载荷在进入这里之前已经整页拒绝。
          final reason = _constraintReason(error);
          if (reason == null) {
            Error.throwWithStackTrace(error, stack);
          }
          await recordConflict(row, reason);
          seq = row.serverSeq;
          continue;
        }
        if (!row.isDeleted) {
          applied.add(row);
          final payload = row.payload!;
          references.addAll(
            AttachmentColumns.values(
              payload.keys.where(AttachmentColumns.isReference),
              payload,
            ).where(AssetStore.isHash),
          );
        }
        seq = row.serverSeq;
      }
      // 未命中本机行的墓碑也要参与比较，避免慢时钟重建同一主键时输给墓碑。
      if (latestMs > txn.now.millisecondsSinceEpoch) {
        await txn.executor.writeGenerated(
          (db) => db.setSyncClock('$latestMs', txn.stamp),
        );
      }
      if (page.hasMore
          ? (seq == after || seq >= page.head)
          : seq != page.head) {
        throw const FormatException('同步分页不完整');
      }
      // 拉取追平到 head 之后检查引用完整性（清单 B11）：外键缺失与关联断头
      // 记入同步冲突面板，不自动删除数据，也不阻断本次游标推进。
      // 跨页时父行可能排在后面。持久化完整核对标记，重启后从中间页继续也能覆盖前页。
      const checkKey = 'sync_verify_references';
      if (page.hasMore) {
        await txn.executor.writeGenerated(
          (db) => db.saveAppMetadata(checkKey, '1', txn.stamp),
        );
      } else {
        final spansPages =
            await txn.executor.selectGenerated(
              (db) => db.appMetaValue(checkKey).getSingleOrNull(),
            ) !=
            null;
        if (spansPages || after == 0) {
          await _verifyReferences(txn, page.head, recordConflict);
          if (spansPages) {
            await txn.executor.writeGenerated(
              (db) => db.deleteMetadata(checkKey),
            );
          }
        } else {
          await _verifyChangedReferences(txn, applied, recordConflict);
        }
      }
      if (conflicts.isNotEmpty) {
        await _writeConflicts(
          txn,
          SyncConflictSummary(items: conflicts, truncated: conflictsTruncated),
        );
      }
      if (references.isNotEmpty) {
        await txn.executor.writeGenerated(
          (db) =>
              db.queueSyncAssets(txn.stamp, jsonEncode(references.toList())),
        );
      }
      await _save(txn, seq, generation);
      checkIdentity();
      return seq;
    }),
  );

  // 增量同步只新增或更新行，墓碑仍保留主键，所以只需核对本页写入的子行与关联。
  Future<void> _verifyChangedReferences(
    WriteTransaction txn,
    List<SyncRowData> changed,
    Future<void> Function(SyncRowData row, String reason) recordConflict,
  ) async {
    final references = <String, Map<String, List<SyncRowData>>>{};
    void add(SyncRowData row, String table, Object? id) {
      if (id is! String ||
          (!syncedTableNames.contains(table) && table != 'action_receipt')) {
        return;
      }
      ((references[table] ??= {})[id] ??= []).add(row);
    }

    for (final row in changed) {
      final data = row.payload;
      if (row.isDeleted || data == null) continue;
      if (row.tableName == 'link') {
        add(row, data['source_table'] as String, data['source_id']);
        add(row, data['target_table'] as String, data['target_id']);
      } else {
        for (final table in const [
          'material',
          'question',
          'attempt',
          'conversation',
        ]) {
          add(row, table, data['${table}_id']);
        }
      }
    }
    for (final entry in references.entries) {
      final rows = await _existingIds(
        txn.executor,
        entry.key,
        entry.value.keys,
      );
      for (final row in rows) {
        entry.value.remove(row['id']);
      }
      for (final missing in entry.value.values.expand((rows) => rows)) {
        await recordConflict(missing, '引用的记录已不存在');
      }
    }
  }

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

    final links = await txn.executor.selectGenerated(
      (db) => db.liveLinkEndpoints().get(),
    );

    final pending = <(String, String, String)>{};
    for (final link in links) {
      for (final (table, id) in [
        (link.sourceTable, link.sourceId),
        (link.targetTable, link.targetId),
      ]) {
        // 本机辅助表中只有操作回执有可供引用核对的 id。
        if (!syncedTableNames.contains(table) && table != 'action_receipt') {
          continue;
        }
        pending.add((link.id, table, id));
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
      final rows = await _existingIds(txn.executor, entry.key, ids);
      final found = {for (final row in rows) row['id'] as String};
      for (final id in ids) {
        if (found.contains(id)) continue;
        for (final linkId in entry.value[id]!) {
          await missing('link', linkId);
        }
      }
    }
  }

  Future<List<Map<String, Object?>>> _existingIds(
    RawExecutor db,
    String table,
    Iterable<String> ids,
  ) => db.rawQuery(
    'SELECT id FROM ${quoteSqlName(table)} WHERE id IN (SELECT value FROM json_each(?))',
    [jsonEncode(ids.toList())],
  );

  // 同步写入完整业务行，字段与本机表逐一核对。
  void _validatePayload(SyncRowData row, List<Map<String, Object?>> columns) {
    final data = row.payload;
    if (data == null) {
      throw const FormatException('同步行缺少业务载荷');
    }
    if (data.length != columns.length) {
      throw FormatException('同步字段与本机版本不符：${row.tableName}');
    }
    for (final column in columns) {
      final name = column['name'] as String;
      if (!data.containsKey(name)) {
        throw FormatException('同步行缺少字段：${row.tableName}.$name');
      }
      final value = data[name];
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

  String get _draftCutoff =>
      formatDateTime(_clock().subtract(const Duration(hours: 72)));
  Future<List<SyncDraft>> drafts() async {
    final rows = await _db.selectGenerated(
      (db) => db.syncDraftsSince(_draftCutoff).get(),
    );
    return rows
        .map((item) {
          final data = jsonDecode(item.value) as List;
          return (
            key: item.key,
            label: data[0] as String,
            text: data[1] as String,
            savedAt: requiredDateTime(item.updatedAt),
          );
        })
        .toList(growable: false);
  }

  Future<void> pruneDrafts() => _tx.run((txn) async {
    await txn.executor.writeGenerated((db) => db.pruneSyncDrafts(_draftCutoff));
  });

  Future<void> _apply(WriteTransaction txn, SyncRowData row) async {
    final field = _draftFields[row.tableName];
    final marker = _editKey(row.tableName, row.rowId);
    final version = field == null
        ? null
        : await txn.executor.selectGenerated(
            (db) => db.appMetaValue(marker).getSingleOrNull(),
          );
    String? previous;
    if (version != null && field != null) {
      final local = await _rowsById(txn.executor, row.tableName, [row.rowId]);
      if (local.isNotEmpty &&
          local.single['updated_at'] == version &&
          local.single['deleted_at'] == null) {
        previous = local.single[field.$2] as String?;
      }
    }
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
      final fields = {
        ...data,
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
    // 本机先上传成功，另一端稍后才上线时仍可能覆盖本机正文。
    // 收到原样回显时保留标记，直到有不同版本或标记到期。
    if (version != null &&
        field != null &&
        (version != updatedAt || previous != row.payload?[field.$2])) {
      if (previous != null &&
          previous.trim().isNotEmpty &&
          previous != row.payload?[field.$2]) {
        final key =
            'sync_draft_${sha256.convert(utf8.encode(jsonEncode([marker, version, previous])))}';
        final label =
            row.tableName == 'material_page' && row.payload?['page_no'] != null
            ? '材料第 ${row.payload!['page_no']} 页'
            : field.$1;
        await txn.executor.writeGenerated(
          (db) => db.saveAppMetadata(
            key,
            jsonEncode([label, previous]),
            formatDateTime(_clock()),
          ),
        );
      }
      await txn.executor.writeGenerated((db) => db.deleteMetadata(marker));
      txn.touchTable('app_meta');
    }
    txn.touchRow(row.tableName, row.rowId);
  }
}

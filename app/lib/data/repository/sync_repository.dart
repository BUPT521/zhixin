import '../../domain/models/server_models.dart';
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

/// 拉取的行与本机已有记录在唯一键上冲突。
///
/// 整页事务已经回滚，游标不前进、本机不覆盖；消息提示用户核对两端数据，
/// 避免把约束错误当成未知故障或悄悄跳过这一行。
class SyncRowConflict implements Exception {
  const SyncRowConflict(this.tableName, this.rowId);

  final String tableName;
  final String rowId;

  @override
  String toString() => '同步的 $tableName 记录（$rowId）与本机现有记录的唯一键冲突，请核对两端数据后再同步';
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
  /// [prepare] 在同一事务里先落本页附件等前置数据：页内任何一行失败时，
  /// 附件登记随整页一起回滚，游标停在原处。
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
      for (final row in page.rows) {
        if (row.serverSeq <= seq ||
            row.serverSeq > page.head ||
            row.rowId.isEmpty ||
            DateTime.tryParse(row.updatedAt) == null) {
          throw const FormatException('无效的同步行');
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
          if (isUniqueConstraintError(error)) {
            Error.throwWithStackTrace(
              SyncRowConflict(row.tableName, row.rowId),
              stack,
            );
          }
          final detail = sqliteConstraintDetail(error);
          if (detail != null) {
            Error.throwWithStackTrace(
              FormatException('同步行不符合本机约束：${row.tableName}（$detail）'),
              stack,
            );
          }
          rethrow;
        }
        seq = row.serverSeq;
      }
      if (page.hasMore
          ? (seq == after || seq >= page.head)
          : seq != page.head) {
        throw const FormatException('同步分页不完整');
      }
      await _save(txn, seq, generation);
      checkIdentity();
      return seq;
    }),
  );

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
    if (DateTime.tryParse(data['created_at'] as String) == null ||
        DateTime.tryParse(data['updated_at'] as String) == null) {
      throw const FormatException('同步行时间无效');
    }
  }

  Future<void> _apply(
    WriteTransaction txn,
    SyncRowData row,
    List<Map<String, Object?>> columns,
  ) async {
    final table = quoteSqlName(row.tableName);
    if (row.isDeleted) {
      DateTime.parse(row.deletedAt!);
      await txn.executor.execute(
        'UPDATE $table SET deleted_at = ?, updated_at = ? WHERE id = ?',
        [row.deletedAt, row.updatedAt, row.rowId],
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
        'updated_at': row.updatedAt,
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

import 'dart:async';

import 'package:drift/drift.dart' show DatabaseConnectionUser;

import '../../domain/rules/read_visibility.dart';
import 'database_gate.dart';
import 'drift/app_database.dart';
import 'live_queries.dart';
import 'raw_executor.dart';
import 'root_zone.dart';

/// 把整库访问收进 [DatabaseGate]：读共享，写、事务与关闭独占（01 第 7 章）。
///
/// 仓库与页面只拿这一个对象，不直接持有底层连接：恢复或清空重建换库后，[resolve]
/// 指向新连接，排队的读取与写入自动转到新库上继续。
class GuardedDatabase implements RawDatabase, IsolateWorkerProvider {
  GuardedDatabase({required this.gate, required this.resolve});

  final DatabaseGate gate;
  final RawDatabase Function() resolve;

  /// 提交落库后、最外层写锁释放后回调受影响的业务表，用于排入同步与索引刷新。
  void Function(Set<String> tables)? onCommitted;

  /// 与 [onCommitted] 同时回调改到的行标识（表名到主键集合）。
  ///
  /// 只有经过 [WriteTransaction] 登记行或同步落库的行才有明细；某个受影响表
  /// 没有对应明细时，订阅方按“需要整表核对”处理，不能把它当成零行变化。
  void Function(Set<String> tables, Map<String, Set<String>> rows)?
  onCommittedWithRows;

  /// 提交收尾回调自身抛错时记录异常；不影响已经提交的写入结果。
  void Function(Object error, StackTrace stack)? onCommitError;

  static final Object _txnScope = Object();
  static final Object _touchedScope = Object();
  static final Object _rowsScope = Object();

  /// 登记当前事务改到的一行；不在写事务里时为空操作。
  static void recordTouchedRow(String table, String rowId) {
    final sink = Zone.current[_rowsScope] as void Function(String, String)?;
    sink?.call(table, rowId);
  }

  RawDatabase get _db => resolve();

  late final TableChanges _changes = TableChanges();
  late final LiveQueries _live = LiveQueries(
    changes: _changes.stream,
    run: _readAfterCommit,
  );

  LiveQueries get live => _live;

  Future<T> _readAfterCommit<T>(Future<T> Function() read) =>
      gate.shared(read, newReader: true);

  @override
  DatabaseConnectionUser? get driftConnection {
    final connection = _currentTxn?.driftConnection ?? _db.driftConnection;
    assert(
      connection == null || connection is AppDatabase,
      '生成查询只能落在 drift 主库上；只读副本与原始执行器没有仓库查询',
    );
    return connection;
  }

  @override
  DatabaseIsolateWorker? get isolateWorker {
    final active = _currentTxn;
    if (active != null) return isolateWorkerOf(active);
    if (isolateWorkerOf(_db) == null) return null;
    return _GuardedIsolateWorker(this);
  }

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      gate.shared(() => query(requireAppDatabase(_currentTxn ?? _db)));

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _write((executor) => query(requireAppDatabase(executor)));

  RawExecutor? get _currentTxn => Zone.current[_txnScope] as RawExecutor?;
  Set<String>? get _currentTouched =>
      Zone.current[_touchedScope] as Set<String>?;

  RawExecutor get raw => this;

  Stream<T> watch<T>({
    required Set<String> tables,
    required Future<T> Function() read,
    ReadVisibility? visible,
  }) => _live.watch(tables: tables, read: read, visible: visible);

  void notifyTables(Iterable<String> tables) =>
      gate.runWithoutScope(() => _changes.publish(tables));

  void notifyAllTables() =>
      gate.runWithoutScope(() => _changes.connectionReplaced());

  void connectionReplaced() {
    _closing = null;
    _live.muted = false;
    notifyAllTables();
  }

  /// 关库前立即停止实时查询发起新的重读。
  void stopLiveQueries() {
    _live.muted = true;
  }

  @override
  Future<void> close({bool permanent = false}) {
    if (permanent && !_permanentlyClosed) {
      _permanentlyClosed = true;
      final pending = _closing;
      if (pending != null) {
        return _closing = pending.then((_) => _closeGateOnly());
      }
      return _closing = gate.holdsExclusive
          ? _closeNow(permanent: true)
          : runWithRealAsync(() => _closeNow(permanent: true));
    }
    return _closing ??= gate.holdsExclusive
        ? _closeNow(permanent: permanent)
        : runWithRealAsync(() => _closeNow(permanent: permanent));
  }

  /// 尚未建出底层连接或已经丢弃连接时，永久关闭访问门并关掉表变更通知流。
  Future<void> closeGate() {
    if (_permanentlyClosed && _closing != null) return _closing!;
    _permanentlyClosed = true;
    _live.muted = true;
    return _closing ??= _closeGateOnly();
  }

  Future<void> _closeGateOnly() => runWithRealAsync(
    () => gate.closeExclusive(_changes.close, permanent: true),
  );

  Future<void> _closeNow({required bool permanent}) async {
    _live.muted = true;
    await gate.closeExclusive(() async {
      await _db.close();
      if (permanent) await _changes.close();
    }, permanent: permanent);
  }

  Future<void>? _closing;
  bool _permanentlyClosed = false;

  @override
  Future<T> transaction<T>(Future<T> Function(RawExecutor txn) action) =>
      runWrite((txn, _) => action(txn));

  @override
  Future<T> withoutForeignKeys<T>(Future<T> Function() action) =>
      gate.exclusive(() => _db.withoutForeignKeys(action));

  /// 在独占写锁保护下执行事务：提交后用清除门权限的执行区发布表变更，并把
  /// 同步与索引等收尾任务排到最外层写锁释放后执行。
  Future<T> runWrite<T>(
    Future<T> Function(RawExecutor txn, Set<String> touchedTables) action,
  ) {
    final active = _currentTxn;
    if (active != null) {
      throw StateError('数据库事务不能嵌套；当前写入请使用传入的事务执行器');
    }
    return gate.exclusive(() {
      final changed = <String>{};
      final changedRows = <String, Set<String>>{};
      void recordRow(String table, String rowId) {
        changedRows.putIfAbsent(table, () => <String>{}).add(rowId);
      }

      return _db
          .transaction<T>(
            (txn) => runZoned(
              () => action(txn, changed),
              zoneValues: {
                _txnScope: txn,
                _touchedScope: changed,
                _rowsScope: recordRow,
              },
            ),
          )
          .then((result) {
            if (changed.isNotEmpty) {
              final batch = Set<String>.unmodifiable(changed);
              final rowBatch = <String, Set<String>>{
                for (final entry in changedRows.entries)
                  entry.key: Set<String>.unmodifiable(entry.value),
              };
              try {
                gate.runWithoutScope(() => _changes.publish(changed));
              } catch (error, stack) {
                // 表变更通知已经抛错也不能把已提交的事务回报为失败。
                _reportCommitError(error, stack);
              }
              gate.scheduleAfterExclusive(
                () => _notifyCommitted(batch, rowBatch),
              );
            }
            return result;
          });
    });
  }

  void _notifyCommitted(Set<String> tables, Map<String, Set<String>> rows) {
    final callback = onCommitted;
    if (callback != null) {
      try {
        callback(tables);
      } catch (error, stack) {
        _reportCommitError(error, stack);
      }
    }
    final rowsCallback = onCommittedWithRows;
    if (rowsCallback != null) {
      try {
        rowsCallback(tables, rows);
      } catch (error, stack) {
        _reportCommitError(error, stack);
      }
    }
  }

  void _reportCommitError(Object error, StackTrace stack) {
    final reporter = onCommitError;
    if (reporter != null) {
      try {
        reporter(error, stack);
      } catch (_) {
        // 诊断记录本身失败时不再让收尾流程抛错，已经提交的写入保持成功。
      }
    } else {
      Zone.current.handleUncaughtError(error, stack);
    }
  }

  Future<T> _write<T>(Future<T> Function(RawExecutor executor) action) {
    final active = _currentTxn;
    if (active != null) return action(active);
    return transaction(action);
  }

  @override
  Future<int> execute(String sql, [List<Object?>? arguments]) {
    final table = _tableHintFromSql(sql);
    return _write((executor) async {
      final result = await executor.execute(sql, arguments);
      // INSERT 返回行号，0 也是有效行号。只有 UPDATE、DELETE 返回影响行数。
      if (table != null &&
          (result != 0 || sqlStatementKind(sql) == SqlStatementKind.insert)) {
        _currentTouched?.add(table);
      }
      return result;
    });
  }

  /// 在独占写锁内、事务之外执行一条没有行数的维护语句。
  ///
  /// `PRAGMA incremental_vacuum` 一类命令不经过 [execute] 的写入事务，直接落到
  /// 当前连接：回收页面的工作量不混进任何业务事务，独占访问保证执行期间没有
  /// 并发的业务读写，异常原样抛给调用方记录。
  Future<void> runExclusiveStatement(String sql) async {
    if (_currentTxn != null) {
      throw StateError('维护语句要在事务之外执行');
    }
    await gate.exclusive(() => _db.execute(sql));
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) {
    final active = _currentTxn;
    if (active != null) return active.rawQuery(sql, arguments);
    return gate.shared(() => _db.rawQuery(sql, arguments));
  }

  static final RegExp _writeTargetRegex = RegExp(
    r'^\s*(?:INSERT\s+(?:OR\s+\w+\s+)?INTO|UPDATE(?:\s+OR\s+\w+)?|DELETE\s+FROM)\s+"?(\w+)"?',
    caseSensitive: false,
  );

  static String? _tableHintFromSql(String sql) {
    final m = _writeTargetRegex.firstMatch(sql);
    return m?.group(1)?.toLowerCase();
  }
}

class _GuardedIsolateWorker implements DatabaseIsolateWorker {
  const _GuardedIsolateWorker(this._guard);

  final GuardedDatabase _guard;

  @override
  Future<Set<String>> currentAssetHashes() => _guard.gate.shared(() {
    final worker = isolateWorkerOf(_guard._db);
    if (worker == null) {
      throw StateError('当前数据库连接不支持后台隔离区计算');
    }
    return worker.currentAssetHashes();
  });
}

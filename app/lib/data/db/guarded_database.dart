import 'dart:async';

import 'package:drift/drift.dart' show DatabaseConnectionUser;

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

  /// 提交落库后在释放独占区前回调受影响的业务表，用于排入语义索引局部增量刷新。
  void Function(Set<String> tables)? onCommitted;

  static final Object _txnScope = Object();
  static final Object _touchedScope = Object();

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
  }) => _live.watch(tables: tables, read: read);

  void notifyTables(Iterable<String> tables) => _changes.publish(tables);

  void notifyAllTables() => _changes.connectionReplaced();

  void connectionReplaced() {
    _closing = null;
    _live.muted = false;
    _changes.connectionReplaced();
  }

  @override
  Future<void> close() => _closing ??= gate.holdsExclusive
      ? _closeNow()
      : runWithRealAsync(_closeNow);

  Future<void> _closeNow() async {
    _live.muted = true;
    await gate.closeExclusive(() => _db.close());
  }

  Future<void>? _closing;

  @override
  Future<T> transaction<T>(Future<T> Function(RawExecutor txn) action) =>
      runWrite((txn, _) => action(txn));

  /// 在独占写锁保护下执行事务，并在提交后、释放写锁前通知订阅者与索引刷新钩子。
  Future<T> runWrite<T>(
    Future<T> Function(RawExecutor txn, Set<String> touchedTables) action,
  ) {
    final active = _currentTxn;
    if (active != null) {
      throw StateError('数据库事务不能嵌套；当前写入请使用传入的事务执行器');
    }
    return gate.exclusive(() {
      final changed = <String>{};
      return _db
          .transaction<T>(
            (txn) => runZoned(
              () => action(txn, changed),
              zoneValues: {_txnScope: txn, _touchedScope: changed},
            ),
          )
          .then((result) {
            if (changed.isNotEmpty) {
              _changes.publish(changed);
              onCommitted?.call(changed);
            }
            return result;
          });
    });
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
      if (table != null) _currentTouched?.add(table);
      return result;
    });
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

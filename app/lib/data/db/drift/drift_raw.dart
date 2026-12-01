import 'dart:async';

import 'package:drift/drift.dart';
import 'package:drift/isolate.dart' show DriftRemoteException;

import '../raw_executor.dart';
import '../root_zone.dart';
import 'app_database.dart';

/// 把 drift 的连接接到版本引擎与备份使用的 [RawExecutor] 上。
///
/// SQL 仍是引擎自己拼的原生语句，这里只负责执行、绑定参数与事务边界；
/// 执行器本身随恢复替换，仓库与页面持有的对象不变。
class DriftRawDatabase implements RawDatabase, IsolateWorkerProvider {
  DriftRawDatabase(this.database, {this._worker, this._onClose});

  final AppDatabase database;
  final DatabaseIsolateWorker? _worker;
  final Future<void> Function()? _onClose;
  Future<void>? _closing;

  @override
  DatabaseConnectionUser get driftConnection => database;

  @override
  DatabaseIsolateWorker? get isolateWorker {
    final worker = _worker;
    if (worker == null) return null;
    return _SerializedIsolateWorker(database, worker);
  }

  DriftRawExecutor get _executor => DriftRawExecutor(database);

  @override
  Future<T> transaction<T>(Future<T> Function(RawExecutor txn) action) =>
      _unwrapRemote(
        () => database.transaction(
          () => action(DriftRawExecutor(database, worker: _worker)),
        ),
      );

  /// 关库：经 drift 关闭后台隔离区与底层连接，并等待隔离区完全退出，确保
  /// 恢复与删库前文件句柄已经释放；重复调用返回同一个 Future。
  @override
  Future<void> close() => _closing ??= runWithRealAsync(_closeNow);

  Future<void> _closeNow() async {
    try {
      await database.close();
    } finally {
      await _onClose?.call();
    }
  }

  @override
  Future<int> execute(String sql, [List<Object?>? arguments]) =>
      _executor.execute(sql, arguments);

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) => _executor.rawQuery(sql, arguments);

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _unwrapRemote(() => query(database));

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _unwrapRemote(() => database.transaction(() => query(database)));
}

/// 单条语句与事务共用的执行器；事务内的对象由 drift 的 Transaction 提供。
class DriftRawExecutor implements RawExecutor, IsolateWorkerProvider {
  DriftRawExecutor(this._db, {this._worker});

  final DatabaseConnectionUser _db;
  final DatabaseIsolateWorker? _worker;

  @override
  DatabaseConnectionUser get driftConnection => _db;

  @override
  DatabaseIsolateWorker? get isolateWorker => _worker;

  @override
  /// 按 [sqlStatementKind] 分派：`customInsert` 在执行完插入后立刻读回新行号，
  /// `customUpdate` 返回受影响行数，其余语句没有行数概念，返回 0。
  ///
  /// 删除与更新一样走 `customUpdate`，只把 `updateKind` 标成删除：drift 没有
  /// `customDelete`，底层的 `runDelete` 只在它自己的写语句里被调用，事务内直接
  /// 调用会与外层的串行队列互等；`customUpdate` 落在当前事务上，两条语句的
  /// 返回值因此都是受影响的行数。
  Future<int> execute(String sql, [List<Object?>? arguments]) =>
      _unwrapRemote(() async {
        switch (sqlStatementKind(sql)) {
          case SqlStatementKind.insert:
            return _db.customInsert(sql, variables: _variables(arguments));
          case SqlStatementKind.update:
            return _db.customUpdate(sql, variables: _variables(arguments));
          case SqlStatementKind.delete:
            return _db.customUpdate(
              sql,
              variables: _variables(arguments),
              updateKind: UpdateKind.delete,
            );
          case SqlStatementKind.other:
            await _db.customStatement(sql, arguments);
            return 0;
        }
      });

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) => _unwrapRemote(
    () => _db
        .customSelect(sql, variables: _variables(arguments))
        .get()
        .then((rows) => [for (final row in rows) row.data]),
  );

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _unwrapRemote(() => query(requireAppDatabase(this)));

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _unwrapRemote(() => query(requireAppDatabase(this)));
}

class _SerializedIsolateWorker implements DatabaseIsolateWorker {
  const _SerializedIsolateWorker(this._database, this._inner);

  final AppDatabase _database;
  final DatabaseIsolateWorker _inner;

  Future<T> _run<T>(Future<T> Function(DatabaseIsolateWorker worker) action) =>
      _unwrapRemote(() => _database.transaction(() => action(_inner)));

  @override
  Future<({String stateDigest, Map<String, String> tableDigests})>
  currentDigests() => _run((worker) => worker.currentDigests());

  @override
  Future<
    ({
      Uint8List payload,
      int rawBytes,
      String stateDigest,
      Map<String, String> tableDigests,
      List<String> assetHashes,
    })
  >
  buildCheckpoint() => _run((worker) => worker.buildCheckpoint());

  @override
  Future<Set<String>> currentAssetHashes() =>
      _run((worker) => worker.currentAssetHashes());

  @override
  Future<({Uint8List bytes, String hash, String digest})?> buildSnapshot({
    required String? headCommitDigest,
  }) => _run(
    (worker) => worker.buildSnapshot(headCommitDigest: headCommitDigest),
  );

  @override
  Future<({int commitId, int checkedCommits, List<String> problems})>
  verifyIntegrity() => _run((worker) => worker.verifyIntegrity());

  @override
  Future<void> exportCurrent({
    required String outputPath,
    required int schemaVersion,
    required String appVersion,
    required String exportedAtIso,
  }) => _run(
    (worker) => worker.exportCurrent(
      outputPath: outputPath,
      schemaVersion: schemaVersion,
      appVersion: appVersion,
      exportedAtIso: exportedAtIso,
    ),
  );
}

Future<T> _unwrapRemote<T>(Future<T> Function() action) async {
  try {
    return await action();
  } on DriftRemoteException catch (error, stack) {
    Error.throwWithStackTrace(
      unwrapDatabaseError(error),
      error.remoteStackTrace ?? stack,
    );
  }
}

List<Variable> _variables(List<Object?>? values) => [
  for (final value in values ?? const <Object?>[]) Variable(value),
];

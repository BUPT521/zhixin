import 'package:drift/drift.dart' show DatabaseConnectionUser;
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';

/// 分别统计生成查询和原生查询，核对列表读取次数。
class CountingDatabase implements RawDatabase {
  CountingDatabase(this._inner);

  final RawDatabase _inner;
  int selects = 0;
  int rawReads = 0;

  @override
  DatabaseConnectionUser? get driftConnection => _inner.driftConnection;

  @override
  Future<int> execute(String sql, [List<Object?>? arguments]) =>
      _inner.execute(sql, arguments);

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) {
    rawReads++;
    return _inner.rawQuery(sql, arguments);
  }

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) {
    selects++;
    return _inner.selectGenerated(query);
  }

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      _inner.writeGenerated(query);

  @override
  Future<T> transaction<T>(Future<T> Function(RawExecutor txn) action) =>
      _inner.transaction(action);

  @override
  Future<T> withoutForeignKeys<T>(Future<T> Function() action) =>
      _inner.withoutForeignKeys(action);

  @override
  Future<void> close() => _inner.close();
}

import '../db/raw_executor.dart';

import '../../domain/rules/time_format.dart';
import '../db/write_transactions.dart';

/// 保存应用本地设置与内部运行状态。
class SettingsRepository {
  const SettingsRepository(this._db);

  final RawDatabase _db;

  Future<int?> cutoffHour() async {
    return _db.selectGenerated((db) => db.cutoffHour().getSingleOrNull());
  }

  Future<void> setCutoffHour(
    int hour,
    DateTime now, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    await executor.execute(
      'INSERT INTO app_meta ("key", value, updated_at) VALUES (?, ?, ?) '
      'ON CONFLICT ("key") DO UPDATE SET value = excluded.value, '
      'updated_at = excluded.updated_at',
      ['day_cutoff_hour', '$hour', formatDateTime(now)],
    );
    transaction?.touchTable('app_meta');
  }

  Future<String?> metadata(String key, {WriteTransaction? transaction}) async {
    return writeExecutor(
      transaction,
      _db,
    ).selectGenerated((db) => db.appMetaValue(key).getSingleOrNull());
  }

  Future<void> setMetadata(
    String key,
    String value,
    DateTime now, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    await executor.execute(
      'INSERT INTO app_meta ("key", value, updated_at) VALUES (?, ?, ?) '
      'ON CONFLICT ("key") DO UPDATE SET value = excluded.value, '
      'updated_at = excluded.updated_at',
      [key, value, formatDateTime(now)],
    );
    transaction?.touchTable('app_meta');
  }
}

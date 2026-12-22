import 'dart:convert';

import '../db/raw_executor.dart';

import '../../domain/rules/time_format.dart';
import '../../domain/rules/uuid_v5.dart';
import '../db/write_transactions.dart';

/// 保存应用本地设置与账号级设置。
///
/// 设置按层级分开（01 第 3 章、清单 B15）：设备偏好走文件，只跟这台机器有关的
/// 开关与同步游标留在本机辅助表 `app_meta`，账号级设置写同步表 `setting`。这里
/// 只管后两层：`metadata` 与 `setMetadata` 读写 `app_meta`；`setting` 开头的方法
/// 按 key 读写同步表，每个键一行，主键由 `setting|<key>` 推出 UUIDv5，同一个键在
/// 两台设备上落到同一行，写入走调用方的写事务并登记 `sync_outbox`。
class SettingsRepository {
  const SettingsRepository(this._db);

  final RawDatabase _db;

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
    Future<void> save(WriteTransaction txn) async {
      await txn.executor.writeGenerated(
        (db) => db.saveAppMetadata(key, value, formatDateTime(now)),
      );
      txn.touchTable('app_meta');
    }

    return transaction == null
        ? WriteTransactions(_db, clock: () => now).run(save)
        : save(transaction);
  }

  /// 账号级设置键的允许写法：`<领域>.<名>` 或 `<领域>.item.<id>`，只用小写
  /// 字母、数字与 `.`、`_`、`-`，不超过 128 字节；写入端校验，读取端对不合规
  /// 的键按没有写入处理。
  static final RegExp settingKeyPattern = RegExp(r'^[a-z0-9._-]{1,128}$');

  static bool isValidSettingKey(String key) => settingKeyPattern.hasMatch(key);

  /// 账号级设置行的主键：由 `setting|<key>` 推出 UUIDv5，两台设备写同一个键得到
  /// 同一行，同步时按行合并而不是各写一行。
  static String settingRowId(String key) => uuidV5('setting|$key');

  /// 读一个账号级设置；没有这一行、已经软删或 `value_json` 顶层不是对象时返回空。
  ///
  /// 这里不写默认值：读取路径保持只读，默认值由调用方从代码里取。
  Future<Map<String, Object?>?> settingValue(
    String key, {
    WriteTransaction? transaction,
  }) async {
    if (!isValidSettingKey(key)) return null;
    final rows = await writeExecutor(transaction, _db).selectGenerated(
      (db) => db.activeSettingValue(settingRowId(key), key).get(),
    );

    if (rows.isEmpty) return null;
    return decodeSettingValue(rows.single);
  }

  /// 按前缀列出没有删除的设置键与解码后的值，按键排序。
  ///
  /// `value_json` 顶层不是对象的行仍然列出键、值为空，调用方据此提示并按规定
  /// 处理；要删掉这类行用 [deleteSetting]，不要把它当成不存在。
  Future<Map<String, Map<String, Object?>?>> settingValues(
    String prefix, {
    WriteTransaction? transaction,
  }) async {
    final rows = await writeExecutor(transaction, _db).selectGenerated(
      (db) => db.settingValuesByPrefix('${_escapeLikePattern(prefix)}%').get(),
    );

    return {for (final row in rows) row.key: decodeSettingValue(row.valueJson)};
  }

  /// 写入一个账号级设置：`value` 必须是 JSON 对象，同一行按主键收敛。
  ///
  /// 写入之后登记 `sync_outbox`（`setting` 在同步表内，键级 LWW）；软删过的键
  /// 重新写入时清掉 `deleted_at`，两端都能看到这个键又回来了。
  Future<void> setSetting(
    String key,
    Map<String, Object?> value,
    WriteTransaction transaction,
  ) async {
    if (!isValidSettingKey(key)) {
      throw ArgumentError.value(
        key,
        'key',
        '设置键只能用小写字母、数字与点、下划线、连字符，且不超过 128 字节',
      );
    }
    final id = settingRowId(key);
    final stamp = transaction.stamp;
    await transaction.executor.writeGenerated(
      (db) => db.saveAccountSetting(id, key, jsonEncode(value), stamp),
    );

    transaction.touchTable('setting');
    await transaction.enqueueOutbox('setting', id);
  }

  /// 软删一个账号级设置：只写 `deleted_at` 与 `updated_at`，删除事实随同步传播。
  ///
  /// 没有这一行或者已经删除时什么都不写，也不登记同步队列。
  Future<void> deleteSetting(String key, WriteTransaction transaction) async {
    if (!isValidSettingKey(key)) {
      throw ArgumentError.value(
        key,
        'key',
        '设置键只能用小写字母、数字与点、下划线、连字符，且不超过 128 字节',
      );
    }
    final id = settingRowId(key);
    final stamp = transaction.stamp;
    final affected = await transaction.executor.writeGenerated(
      (db) => db.deleteAccountSetting(stamp, id),
    );

    transaction.touchTable('setting');
    if (affected > 0) await transaction.enqueueOutbox('setting', id);
  }
}

/// 解码 `value_json`：顶层不是 JSON 对象时返回空，按“没有写入”处理（B15）。
///
/// 别的版本写进来的未知成员原样留在返回值里，写回时一起保留，不因本版本不认识
/// 而丢弃。
Map<String, Object?>? decodeSettingValue(Object? raw) {
  if (raw is! String) return null;
  Object? value;
  try {
    value = jsonDecode(raw);
  } on FormatException {
    return null;
  }
  if (value is! Map) return null;
  return {for (final entry in value.entries) '${entry.key}': entry.value};
}

/// 把前缀里的 LIKE 通配符转义成普通字符，避免 `%` 与 `_` 被当成模式。
String _escapeLikePattern(String value) =>
    value.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../domain/rules/schema_version.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../asset_store.dart';
import 'drift/app_database.dart';
import 'drift/drift_raw.dart';
import 'drift/tables.dart' show syncedTableNames;
import 'raw_executor.dart';
import 'root_zone.dart';
import 'schema_upgrade.dart';
import 'sqlite_settings.dart';
import 'sql.dart';

/// 本地 SQLite 库文件名。
const String zhixinDbFileName = 'zhixin.db';

/// 与库文件同名的附属文件：回滚日志、WAL 与共享内存。
const List<String> zhixinDbSideFiles = ['-journal', '-wal', '-shm'];

/// 在后台 isolate 中打开（必要时新建或从 v33–v36 无损升级）本地库（Schema 37）。
Future<RawDatabase> openZhixinDatabase({
  required String path,
  Clock clock = systemClock,
}) => runWithRealAsync(() => _openZhixinDatabase(path: path, clock: clock));

Future<RawDatabase> _openZhixinDatabase({
  required String path,
  Clock clock = systemClock,
}) async {
  await upgradeClientDatabaseIfNeeded(path: path, clock: clock);
  final readyPort = ReceivePort();
  final exitPort = ReceivePort();
  final exitCompleter = Completer<void>();
  Isolate? isolate;
  late final StreamSubscription<Object?> exitSub;
  exitSub = exitPort.listen((_) {
    if (!exitCompleter.isCompleted) exitCompleter.complete();
    unawaited(exitSub.cancel());
    exitPort.close();
  });
  try {
    isolate = await Isolate.spawn(
      _databaseIsolateMain,
      _DbIsolateStartup(path: path, readyPort: readyPort.sendPort),
      onExit: exitPort.sendPort,
      debugName: 'Zhixin database isolate',
    );
    final readyMessage = await Future.any<Object?>([
      readyPort.first,
      exitCompleter.future.then<Object?>(
        (_) => _DbWorkerReply.fail(
          StateError('后台数据库隔离区在就绪前退出'),
          StackTrace.current.toString(),
        ),
      ),
    ]);
    readyPort.close();
    if (readyMessage is _DbWorkerReply) {
      Error.throwWithStackTrace(
        readyMessage.error!,
        StackTrace.fromString(readyMessage.stack ?? ''),
      );
    }
    final ports = readyMessage! as List<Object?>;
    final connectPort = ports[0]! as SendPort;
    final workerPort = ports[1]! as SendPort;
    final driftIsolate = DriftIsolate.fromConnectPort(
      connectPort,
      serialize: false,
    );
    final connection = await driftIsolate.connect(singleClientMode: true);
    final app = AppDatabase(connection);
    final worker = _IsolateDbWorker(
      workerPort,
      closedFuture: exitCompleter.future,
    );
    final raw = DriftRawDatabase(
      app,
      worker: worker,
      onClose: () => exitCompleter.future,
    );
    try {
      await raw.rawQuery('PRAGMA user_version');
      await _seedIfNeeded(raw, clock);
      return raw;
    } catch (_) {
      await raw.close();
      rethrow;
    }
  } catch (_) {
    readyPort.close();
    if (isolate == null) {
      await exitSub.cancel();
      exitPort.close();
    } else if (!exitCompleter.isCompleted) {
      isolate.kill(priority: Isolate.immediate);
      await exitCompleter.future;
    }
    rethrow;
  }
}

/// 在当前调用者所在的后台 isolate 里直接打开库文件；仅用于恢复预检临时库检查。
Future<RawDatabase> openZhixinDatabaseInCurrentIsolate({
  required String path,
  String? assetsDir,
  Clock clock = systemClock,
}) async {
  await upgradeClientDatabaseIfNeeded(
    path: path,
    assetsDir: assetsDir,
    clock: clock,
    inCurrentIsolate: true,
  );
  final file = File(path);
  await file.parent.create(recursive: true);
  final app = AppDatabase(
    NativeDatabase(file, setup: configureZhixinSqliteDatabase),
  );
  final raw = DriftRawDatabase(app);
  try {
    await raw.rawQuery('PRAGMA user_version');
    await _seedIfNeeded(raw, clock);
    return raw;
  } catch (_) {
    await raw.close();
    rethrow;
  }
}

Future<void> _seedIfNeeded(RawDatabase db, Clock clock) async {
  final existing = await selectRows(
    db,
    'app_meta',
    where: 'key = ?',
    whereArgs: ['schema_version'],
    limit: 1,
  );
  final now = formatDateTime(clock());
  final watermark = await db.rawQuery(
    "SELECT 1 FROM app_meta WHERE key = 'hlc_last_ms'",
  );
  if (watermark.isEmpty) {
    // 旧库可能保留带时区偏移的时间，先换算成毫秒再比较。
    final maxima = [
      for (final table in syncedTableNames)
        for (final column in ['updated_at', 'deleted_at'])
          'SELECT max(julianday($column)) AS jd FROM $table',
    ].join(' UNION ALL ');
    await db.execute(
      "INSERT OR IGNORE INTO app_meta (key,value,updated_at) "
      "SELECT 'hlc_last_ms', CAST(round((max(jd) - 2440587.5) * 86400000) AS INTEGER), ? "
      "FROM ($maxima) HAVING max(jd) IS NOT NULL",
      [now],
    );
  }
  if (existing.isEmpty) {
    await insertRow(db, 'app_meta', {
      'key': 'schema_version',
      'value': '$zhixinSchemaVersion',
      'updated_at': now,
    }, replace: true);
  }
  final existingSync = await selectRows(
    db,
    'app_meta',
    where: 'key = ?',
    whereArgs: [syncProtocolVersionMetaKey],
    limit: 1,
  );
  if (existingSync.isEmpty) {
    await insertRow(db, 'app_meta', {
      'key': syncProtocolVersionMetaKey,
      'value': '$zhixinSyncProtocolVersion',
      'updated_at': now,
    }, replace: true);
  }
}

class _DbIsolateStartup {
  const _DbIsolateStartup({required this.path, required this.readyPort});

  final String path;
  final SendPort readyPort;
}

class _DbWorkerRequest {
  const _DbWorkerRequest({required this.replyPort, required this.op});

  final SendPort replyPort;
  final String op;
}

class _DbWorkerReply {
  const _DbWorkerReply.ok(this.value)
    : success = true,
      error = null,
      stack = null;

  const _DbWorkerReply.fail(this.error, this.stack)
    : success = false,
      value = null;

  final bool success;
  final Object? value;
  final Object? error;
  final String? stack;
}

void _databaseIsolateMain(_DbIsolateStartup startup) {
  sqlite.Database? sqliteDb;
  ReceivePort? workerPort;
  try {
    final file = File(startup.path);
    file.parent.createSync(recursive: true);
    sqliteDb = sqlite.sqlite3.open(startup.path);
    configureZhixinSqliteDatabase(sqliteDb);
    workerPort = ReceivePort('zhixin db worker');
    final sqliteRaw = SqliteRawDatabase(sqliteDb);
    var queue = Future<void>.value();
    final portToClose = workerPort;
    final driftIsolate = DriftIsolate.inCurrent(
      () => DatabaseConnection(NativeDatabase.opened(sqliteDb!)),
      killIsolateWhenDone: true,
      serialize: false,
      shutdownAfterLastDisconnect: true,
      beforeShutdown: portToClose.close,
    );
    workerPort.listen((message) {
      if (message is! _DbWorkerRequest) return;
      queue = queue.then((_) async {
        try {
          final value = await _handleDbWorkerRequest(sqliteRaw, message);
          message.replyPort.send(_DbWorkerReply.ok(value));
        } catch (error, stack) {
          message.replyPort.send(_DbWorkerReply.fail(error, stack.toString()));
        }
      });
    });
    startup.readyPort.send([driftIsolate.connectPort, workerPort.sendPort]);
  } catch (error, stack) {
    workerPort?.close();
    try {
      sqliteDb?.close();
    } catch (_) {}
    startup.readyPort.send(_DbWorkerReply.fail(error, stack.toString()));
  }
}

Future<Object?> _handleDbWorkerRequest(
  SqliteRawDatabase db,
  _DbWorkerRequest request,
) async {
  switch (request.op) {
    case 'currentAssetHashes':
      return (await AssetStore.currentHashes(db)).toList(growable: false);
    default:
      throw UnsupportedError('未知的数据库隔离区操作：${request.op}');
  }
}

class _IsolateDbWorker implements DatabaseIsolateWorker {
  const _IsolateDbWorker(this._port, {required this.closedFuture});

  final SendPort _port;
  final Future<void> closedFuture;

  Future<Object?> _call(String op) async {
    final reply = ReceivePort();
    try {
      _port.send(_DbWorkerRequest(replyPort: reply.sendPort, op: op));
      final result = await Future.any<_DbWorkerReply>([
        reply.first.then((value) => value! as _DbWorkerReply),
        closedFuture.then(
          (_) => _DbWorkerReply.fail(
            StateError('后台数据库隔离区已关闭'),
            StackTrace.current.toString(),
          ),
        ),
      ]);
      if (!result.success) {
        Error.throwWithStackTrace(
          result.error!,
          StackTrace.fromString(result.stack ?? ''),
        );
      }
      return result.value;
    } finally {
      reply.close();
    }
  }

  @override
  Future<Set<String>> currentAssetHashes() async {
    final result = (await _call('currentAssetHashes'))! as List<Object?>;
    return result.cast<String>().toSet();
  }
}

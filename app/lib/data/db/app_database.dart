import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../domain/rules/attachments.dart';
import '../../domain/rules/schema_version.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../revisions/asset_store.dart';
import '../revisions/revision_digest.dart';
import '../revisions/revision_engine.dart';
import '../revisions/revision_package.dart';
import 'drift/app_database.dart';
import 'drift/drift_raw.dart';
import 'raw_executor.dart';
import 'root_zone.dart';
import 'schema_upgrade.dart';
import 'sql.dart';

/// 库文件。库文件放在应用私有目录，导出时整份复制。
///
/// 31 之后的那一次变化按数据库结构过度设计审查第 9 节收口：记忆召回改为本机
/// 缓冲表，附件引用列与列组显式声明，删掉恒等的列与重复索引，提交类型不再
/// 区分远端（S16 至 S23、V16 至 V18）。
const String zhixinDbFileName = 'zhixin.db';

/// 与库文件同名的附属文件：回滚日志、WAL 与共享内存。
const List<String> zhixinDbSideFiles = ['-journal', '-wal', '-shm'];

/// 在后台 isolate 中打开（必要时新建）本地库，并等建库、迁移与版本引擎就绪后返回。
///
/// 连接与 SQLite 句柄都留在后台 isolate，主 isolate 不持有底层 `sqlite3`
/// 连接，关闭时等后台 isolate 完全退出后再释放文件；投影编码、摘要重算与
/// 完整性检查也直接在后台 isolate 内完成，只把结果传回主 isolate。测试的内存
/// 库继续使用 `AppDatabase.memory()`。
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
      // 不设超时 Timer：组件测试的 FakeAsync 会把未到期的 Timer 判成泄漏；
      // DriftServer 收到 terminateAll 后会关闭底层连接并结束隔离区，触发 onExit。
      onClose: () => exitCompleter.future,
    );
    try {
      // 触发一次查询，让 drift 在后台 isolate 完成建表、迁移与 WAL 配置。
      await raw.rawQuery('PRAGMA user_version');
      await RevisionEngine(
        clock: clock,
        assets: AssetStore(
          assetsDir: p.join(p.dirname(path), assetsDirName),
          clock: clock,
        ),
      ).initialize(raw, seed: () => _seed(raw, zhixinSchemaVersion, clock));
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

/// 在当前调用者所在的后台 isolate 里直接打开库文件；仅用于恢复预检等已经
/// 运行在短任务 isolate 内的暂存库检查，避免再多开一层 isolate。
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
    await RevisionEngine(
      clock: clock,
      assets: AssetStore(
        assetsDir: assetsDir ?? p.join(p.dirname(path), assetsDirName),
        clock: clock,
      ),
    ).initialize(raw, seed: () => _seed(raw, zhixinSchemaVersion, clock));
    return raw;
  } catch (_) {
    await raw.close();
    rethrow;
  }
}

Future<void> _seed(RawDatabase db, int version, Clock clock) async {
  final now = formatDateTime(clock());
  await insertRow(db, 'app_meta', {
    'key': 'schema_version',
    'value': '$version',
    'updated_at': now,
  }, replace: true);
  // 协议版本与库结构版本分开演进（ADR-0102）：新建的库也记下当时的协议版本，
  // 下一次结构升级按它判断同步位置，而不是拿库版本代替。
  await insertRow(db, 'app_meta', {
    'key': syncProtocolVersionMetaKey,
    'value': '$zhixinSyncProtocolVersion',
    'updated_at': now,
  }, replace: true);
}

class _DbIsolateStartup {
  const _DbIsolateStartup({required this.path, required this.readyPort});

  final String path;
  final SendPort readyPort;
}

class _DbWorkerRequest {
  const _DbWorkerRequest({
    required this.replyPort,
    required this.op,
    required this.args,
  });

  final SendPort replyPort;
  final String op;
  final Map<String, Object?> args;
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
    final engine = RevisionEngine(
      assets: AssetStore(
        assetsDir: p.join(p.dirname(startup.path), assetsDirName),
      ),
    );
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
          final value = await _handleDbWorkerRequest(
            sqliteRaw,
            engine,
            message,
          );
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
    } catch (_) {
      // 保留打开时的原始错误。
    }
    startup.readyPort.send(_DbWorkerReply.fail(error, stack.toString()));
  }
}

Future<Object?> _handleDbWorkerRequest(
  SqliteRawDatabase db,
  RevisionEngine engine,
  _DbWorkerRequest request,
) async {
  switch (request.op) {
    case 'currentDigests':
      final digests = await engine.currentDigests(db);
      return [digests.stateDigest, digests.tableDigests];
    case 'buildCheckpoint':
      final projection = await engine.readProjection(db);
      final rawBytes = utf8.encode(encodeProjection(projection));
      final payload = Uint8List.fromList(gzip.encode(rawBytes));
      final digests = revisionDigests(projection);
      final assetHashes = AssetStore.hashesInProjection(projection)
          .toList(growable: false);
      return [
        payload,
        rawBytes.length,
        digests.stateDigest,
        digests.tableDigests,
        assetHashes,
      ];
    case 'currentAssetHashes':
      return (await AssetStore.currentHashes(db)).toList(growable: false);
    case 'buildSnapshot':
      final headCommitDigest = request.args['headCommitDigest'] as String?;
      final projection = await engine.readProjection(db);
      final digest = revisionStateDigest(projection);
      if (headCommitDigest != digest) return null;
      final bytes = encodeSnapshotBytes(projection);
      final hash = AssetStore.hashBytes(bytes);
      return [bytes, hash, digest];
    case 'verifyIntegrity':
      final report = await engine.verifyIntegrity(db);
      return [report.commitId, report.checkedCommits, report.problems];
    case 'exportCurrent':
      await RevisionPackageService.exportCurrentInProcess(
        db,
        engine: engine,
        assets: engine.assets,
        outputPath: request.args['outputPath']! as String,
        schemaVersion: request.args['schemaVersion']! as int,
        appVersion: request.args['appVersion']! as String,
        exportedAtIso: request.args['exportedAtIso']! as String,
      );
      return null;
    default:
      throw UnsupportedError('未知的数据库隔离区操作：${request.op}');
  }
}

class _IsolateDbWorker implements DatabaseIsolateWorker {
  const _IsolateDbWorker(this._port, {required this.closedFuture});

  final SendPort _port;
  final Future<void> closedFuture;

  Future<Object?> _call(
    String op, [
    Map<String, Object?> args = const {},
  ]) async {
    final reply = ReceivePort();
    try {
      _port.send(
        _DbWorkerRequest(replyPort: reply.sendPort, op: op, args: args),
      );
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
  Future<({String stateDigest, Map<String, String> tableDigests})>
  currentDigests() async {
    final result = (await _call('currentDigests'))! as List<Object?>;
    return (
      stateDigest: result[0]! as String,
      tableDigests: (result[1]! as Map).cast<String, String>(),
    );
  }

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
  buildCheckpoint() async {
    final result = (await _call('buildCheckpoint'))! as List<Object?>;
    return (
      payload: result[0]! as Uint8List,
      rawBytes: result[1]! as int,
      stateDigest: result[2]! as String,
      tableDigests: (result[3]! as Map).cast<String, String>(),
      assetHashes: (result[4]! as List).cast<String>(),
    );
  }

  @override
  Future<Set<String>> currentAssetHashes() async {
    final result = (await _call('currentAssetHashes'))! as List<Object?>;
    return result.cast<String>().toSet();
  }

  @override
  Future<({Uint8List bytes, String hash, String digest})?> buildSnapshot({
    required String? headCommitDigest,
  }) async {
    final result = await _call('buildSnapshot', {
      'headCommitDigest': headCommitDigest,
    }) as List<Object?>?;
    if (result == null) return null;
    return (
      bytes: result[0]! as Uint8List,
      hash: result[1]! as String,
      digest: result[2]! as String,
    );
  }

  @override
  Future<({int commitId, int checkedCommits, List<String> problems})>
  verifyIntegrity() async {
    final result = (await _call('verifyIntegrity'))! as List<Object?>;
    return (
      commitId: result[0]! as int,
      checkedCommits: result[1]! as int,
      problems: (result[2]! as List).cast<String>(),
    );
  }

  @override
  Future<void> exportCurrent({
    required String outputPath,
    required int schemaVersion,
    required String appVersion,
    required String exportedAtIso,
  }) async {
    await _call('exportCurrent', {
      'outputPath': outputPath,
      'schemaVersion': schemaVersion,
      'appVersion': appVersion,
      'exportedAtIso': exportedAtIso,
    });
  }
}

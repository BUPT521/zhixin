import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/undo_guards/undo_guards.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/drift/drift_raw.dart';
import 'package:zhixin/data/db/guarded_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/revisions/asset_store.dart';
import 'package:zhixin/data/revisions/revision_engine.dart';
import 'package:zhixin/data/revisions/revision_service.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

/// 在 Dart VM 上开一份 drift 内存库；每个用例各自一份，互不影响。
///
/// 与生产打开流程一致，由版本引擎安装版本采集触发器，并清理旧库的关键词
/// 索引派生对象。
Future<RawDatabase> openTestDb() async {
  final app = AppDatabase.memory();
  final raw = DriftRawDatabase(app);
  await insertRow(raw, 'app_meta', {
    'key': 'schema_version',
    'value': '$zhixinSchemaVersion',
    'updated_at': '2026-11-10 10:00:00',
  }, replace: true);
  await insertRow(raw, 'app_meta', {
    'key': syncProtocolVersionMetaKey,
    'value': '$zhixinSyncProtocolVersion',
    'updated_at': '2026-11-10 10:00:00',
  }, replace: true);
  await RevisionEngine().initialize(raw);
  return raw;
}

/// 用例自己的时钟：提交时间、保留窗口这类按时间判断的行为由用例决定时刻。
///
/// 起点默认固定；需要“过几天再写”时显式推进，保留口径与自动裁剪因此可复现。
class MutableTestClock {
  MutableTestClock([DateTime? start]) : now = start ?? DateTime(2026, 1, 1, 9);

  DateTime now;

  DateTime call() => now;

  void advance(Duration duration) => now = now.add(duration);
}

/// 带数据版本的测试库：每次写入形成提交，回执与撤销读提交历史。
///
/// 与生产装配一致：仓库拿 [GuardedDatabase]，图片缓存指向临时目录。需要固定
/// 时钟或数据变更回调时从这里传，不再各自搭一遍。
///
/// 两个用例保留自己的装配，因为要用文件库而不是内存库：`revision_package_test`
/// 要 `VACUUM INTO` 与整库快照，`revision_flow_discussion_test` 要在恢复时
/// 真正替换库文件。
class TestRig {
  TestRig({
    required this.raw,
    required this.db,
    required this.engine,
    required this.revisions,
    required this.filesDir,
  });

  final RawDatabase raw;
  final GuardedDatabase db;
  final RevisionEngine engine;
  final RevisionService revisions;
  final String filesDir;

  Future<void> close() => raw.close();
}

Future<TestRig> openTestRig({
  Clock clock = systemClock,
  RevisionEngine? engine,
  DatabaseGate? gate,
  Future<void> Function()? onDataChanged,
  AttachmentCache? cache,
}) async {
  final dir = await Directory.systemTemp.createTemp('zhixin_test_rig');
  final raw = await openTestDb();
  final revisionEngine = engine ?? RevisionEngine(clock: clock);
  final db = GuardedDatabase(
    gate: gate ?? DatabaseGate(),
    resolve: () => raw,
    revisions: revisionEngine,
  );
  final revisions = RevisionService(
    db: db,
    raw: () => raw,
    engine: revisionEngine,
    clock: clock,
    cache: cache ?? AttachmentCache(filesDir: () => dir.path),
    onDataChanged: onDataChanged,
  );
  return TestRig(
    raw: raw,
    db: db,
    engine: revisionEngine,
    revisions: revisions,
    filesDir: dir.path,
  );
}

/// 带应用层撤销规则的测试库。
///
/// 装配与 [openTestRig] 一致，额外注册应用层的撤销业务约束与可撤销表名单：
/// 数据层不再内置业务规则，涉及撤销的用例都用这一份，其余用例继续用
/// [openTestRig]。
Future<TestRig> openTestRigWithUndoRules({
  Clock clock = systemClock,
  RevisionEngine? engine,
  DatabaseGate? gate,
  Future<void> Function()? onDataChanged,
  AttachmentCache? cache,
  void Function(Object error, StackTrace? stack)? onCacheFailure,
}) async {
  final dir = await Directory.systemTemp.createTemp('zhixin_test_rig');
  final raw = await openTestDb();
  final revisionEngine = engine ?? RevisionEngine(clock: clock);
  final db = GuardedDatabase(
    gate: gate ?? DatabaseGate(),
    resolve: () => raw,
    revisions: revisionEngine,
  );
  final revisions = RevisionService(
    db: db,
    raw: () => raw,
    engine: revisionEngine,
    clock: clock,
    cache: cache ?? AttachmentCache(filesDir: () => dir.path),
    undoGuards: defaultUndoGuards,
    onDataChanged: onDataChanged,
    onCacheFailure: onCacheFailure,
  );
  return TestRig(
    raw: raw,
    db: db,
    engine: revisionEngine,
    revisions: revisions,
    filesDir: dir.path,
  );
}

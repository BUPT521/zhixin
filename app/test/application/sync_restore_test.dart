// 数据版本对照 git 的改进方案（G5）的验收用例。
//
// 整库恢复旧备份会把库里的同步位置一起带回备份那一刻，账号偏好却仍然有效；
// 下一次同步从旧位置拉取，本设备在备份之后推送的提交又被当成远端提交重新
// 应用，恢复的效果被同步撤回。用例在文件库上走真实的恢复流程（替换库文件），
// 阶段 1 的 3.4 短期修复落地之前应当失败。
//
// 第二个用例核对补记提交的自包含：恢复前的本机投影里有服务端序列中不存在的
// 行，按它算差异会把引用了父行的子行写成 update，其他设备从空库回放时外键
// 约束失败（Issue #24）。补记提交以服务端已经确认的投影为基准，父行按新增写全。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/application/repository_integrity.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/backup/data_version_service.dart';
import 'package:zhixin/data/backup/restore_point_store.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/guarded_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/revisions/asset_store.dart';
import 'package:zhixin/data/revisions/revision_engine.dart';
import 'package:zhixin/data/revisions/revision_package.dart';
import 'package:zhixin/data/revisions/revision_service.dart';
import 'package:zhixin/domain/models/result.dart';

import '../support/fake_server.dart';
import '../support/restore_helpers.dart';
import '../support/sync_rig.dart';
import '../support/test_db.dart';

void main() {
  late FakeServer server;
  late TestClock clock;
  late _RestoreFixture fixture;

  setUp(() async {
    server = FakeServer();
    clock = TestClock();
    fixture = await _openFixture(server, clock);
  });

  tearDown(() async {
    await fixture.close();
  });

  test('开着同步恢复一份旧备份后再同步一次，本机保持恢复后的内容，另一台设备得到同样内容'
      '（G5）', () async {
    final device = fixture.device;
    final dataVersions = fixture.dataVersions;

    // 全新库：首次同步把库里的初始设置作为基线上传，同步状态就此建立。
    await device.sync.syncNow(confirmBaseline: true);
    await fixture.addMemory('m1', '喜欢先看例子');
    await device.sync.syncNow();
    final userId = (await device.account.snapshot()).session!.userId;
    final headAfterFirstPush = server.headOf(userId);
    expect(
      server.commits[userId]!.last['action'],
      '新增记忆',
      reason: '准备阶段：一条记忆推上去之后服务端最后一条是这次写入',
    );

    // 备份一份“只有 m1”的旧数据：备份里也有当时的同步位置。
    final backupPath = p.join(fixture.home.path, 'backup.zip');
    await dataVersions.backupRepository(backupPath);
    final backup = await File(backupPath).readAsBytes();

    // 备份之后又同步了一条记忆：服务端与库里的同步位置都前进了一条。
    await fixture.addMemory('m2', '备份之后才有的记忆');
    await device.sync.syncNow();
    expect(
      server.headOf(userId),
      headAfterFirstPush + 1,
      reason: '准备阶段：备份之后的写入也推到了服务端',
    );
    expect(await fixture.memoryIds(), ['m1', 'm2'], reason: '准备阶段：备份之后本机有两条记忆');

    // 整库恢复旧备份：本机数据与同步位置一起回到备份那一刻，比服务端落后一步。
    final restored = await restoreFromBytes(dataVersions, backup);
    expect(
      restored,
      isA<Success<String?>>(),
      reason: '准备阶段：版本库备份应当能恢复：${restored.failureOrNull?.message}',
    );
    expect(await fixture.memoryIds(), ['m1'], reason: '准备阶段：恢复之后本机只有备份里的 m1');

    // 恢复补记的是一条供同步使用的差异；本机数据在换库时已经就位，重放不能把
    // 它当成一次真实变化（Issue #23）。
    final afterRestore = await checkRepositoryIntegrity(fixture.revisions);
    expect(
      afterRestore.problems,
      isEmpty,
      reason: '恢复之后完整性检查应当通过：${afterRestore.problems.join("；")}',
    );

    // 开着同步再同步一次：不能从旧位置把恢复之前的 m2 拉回来。
    await syncAfterRestore(device.sync);
    final afterSync = await fixture.memoryIds();
    expect(
      afterSync,
      ['m1'],
      reason:
          '恢复之后同步又把备份之后的改动拉了回来：本机现在是 $afterSync，'
          '期望只有 m1（服务端序列 ${server.headOf(userId)} 条，'
          '库里同步位置 ${await syncPositions(fixture.raw)}）',
    );

    // 另一台设备同步之后应当拿到同样的内容。
    final bRig = await openTestRig(clock: clock.call);
    final b = await openSyncDevice(
      server,
      rig: bRig,
      email: 'a@example.com',
      register: false,
      deviceId: 'device-b',
      clock: clock,
    );
    addTearDown(b.close);
    await b.sync.syncNow();
    final onB = [for (final row in await testMemories(b.rig)) row['id']];
    expect(
      onB,
      ['m1'],
      reason:
          '另一台设备同步之后应当只有恢复后的 m1：实际 $onB（本机 ${await fixture.memoryIds()}，'
          '服务端序列 ${server.headOf(userId)} 条）',
    );
    final onBIntegrity = await checkRepositoryIntegrity(b.rig.revisions);
    expect(
      onBIntegrity.problems,
      isEmpty,
      reason:
          '另一台设备应用恢复提交之后完整性检查应当通过：'
          '${onBIntegrity.problems.join("；")}',
    );
    final localIntegrity = await checkRepositoryIntegrity(fixture.revisions);
    expect(
      localIntegrity.problems,
      isEmpty,
      reason: '同步之后的完整性检查应当通过：${localIntegrity.problems.join("；")}',
    );
  });

  test('恢复补记的提交以服务端已知状态为基准，引用的父行按新增写全（Issue #24）', () async {
    final device = fixture.device;

    await device.sync.syncNow(confirmBaseline: true);
    await fixture.addMemory('m1', '喜欢先看例子');
    await device.sync.syncNow();
    final userId = (await device.account.snapshot()).session!.userId;
    final headAfterSync = server.headOf(userId);

    // 讨论与消息分两次写入、各是一条本机提交，都还没有推送：服务端序列里没有
    // 讨论的父行，消息的 insert 引用了它。
    await fixture.db.command((txn) async {
      await insertRow(txn, 'conversation', {
        'id': 'c1',
        'title': '本机先有的讨论',
        'entry_kind': 'text',
        'created_at': '2026-11-30 10:00:00',
        'updated_at': '2026-11-30 10:00:00',
      });
    }, label: '新建讨论');
    await fixture.db.command((txn) async {
      await insertRow(txn, 'message', {
        'id': 'msg1',
        'conversation_id': 'c1',
        'role': 'user',
        'content': '这一行引用的讨论还没有推上去',
        'created_at': '2026-11-30 10:01:00',
      });
    }, label: '新增消息');

    // 备份一份包含讨论与消息的状态，再把消息删掉：恢复旧备份会把消息带回来。
    final backupPath = p.join(fixture.home.path, 'before-delete.zip');
    await fixture.dataVersions.backupRepository(backupPath);
    final backup = await File(backupPath).readAsBytes();
    await fixture.db.command((txn) async {
      await deleteRows(txn, 'message', where: 'id = ?', whereArgs: ['msg1']);
    }, label: '删除消息');

    final restored = await restoreFromBytes(fixture.dataVersions, backup);
    expect(restored, isA<Success<String?>>(), reason: '恢复备份应当成功');
    await syncAfterRestore(device.sync);

    // 恢复补记的提交必须以服务端已知的状态为基准：讨论与服务端没有，按新增写；
    // 消息引用了它，同样按新增写。只写消息会让其他设备回放时找不到父行。
    final pushed = server.commits[userId]!;
    final align = pushed.last;
    expect(align['action'], '恢复旧备份', reason: '最后推上去的是补记的恢复提交');
    final inserts = {
      for (final change in align['changes']! as List)
        if (change['op'] == 'insert') '${change['table']}/${change['row_key']}',
    };
    expect(
      inserts,
      containsAll(<String>['conversation/c1', 'message/msg1']),
      reason: '服务端没有的行要按新增写全：实际 $inserts',
    );

    // 另一台设备从空库回放整条序列（把快照去掉，坏提交没有快照可以绕过）：
    // 补记提交自包含，回放不再撞外键。
    server.snapshots.remove(userId);
    final bRig = await openTestRig(clock: clock.call);
    final b = await openSyncDevice(
      server,
      rig: bRig,
      email: 'a@example.com',
      register: false,
      deviceId: 'device-b',
      clock: clock,
    );
    addTearDown(b.close);
    await b.sync.syncNow();
    expect(await testMemoryContent(b.rig, 'm1'), '喜欢先看例子');
    final conversations = await b.rig.raw.rawQuery(
      'SELECT id FROM conversation ORDER BY id',
    );
    expect([for (final row in conversations) row['id']], ['c1']);
    final messages = await b.rig.raw.rawQuery(
      'SELECT id FROM message ORDER BY id',
    );
    expect([for (final row in messages) row['id']], ['msg1']);
    expect(
      server.headOf(userId),
      greaterThan(headAfterSync),
      reason: '补记提交要把恢复后的状态同步到服务端',
    );
  });
}

/// 恢复用例的设备装配：文件库、换库之后重开连接、同步服务与数据版本服务。
class _RestoreFixture {
  _RestoreFixture({
    required this.home,
    required this.filesDir,
    required this.dbPath,
    required this.clock,
  });

  final Directory home;
  final String filesDir;
  final String dbPath;
  final TestClock clock;
  late RawDatabase raw;
  late RevisionEngine engine;
  late GuardedDatabase db;
  late RevisionService revisions;
  late SyncDevice device;
  late DataVersionService dataVersions;

  /// 与生产一致：换库之后重新打开连接，并按全部表补发一次重读通知。
  Future<RawDatabase> reopen() async {
    raw = await openZhixinDatabase(path: dbPath, clock: clock.call);
    db.connectionReplaced();
    return raw;
  }

  Future<void> addMemory(String id, String content) => db.command((txn) async {
    await insertRow(txn, 'memory', {
      'id': id,
      'kind': 'semantic',
      'content': content,
      'scope': null,
      'source_kind': 'user',
      'source_id': null,
      'valid_until': null,
      'status': 'active',
      'created_at': '2026-11-17 10:00:00',
      'updated_at': '2026-11-17 10:00:00',
    });
  }, label: '新增记忆');

  Future<List<Object?>> memoryIds() async => [
    for (final row in await raw.rawQuery('SELECT id FROM memory ORDER BY id'))
      row['id'],
  ];

  Future<void> close() async {
    device.sync.dispose();
    device.account.dispose();
    await raw.close();
    if (await home.exists()) await home.delete(recursive: true);
  }
}

Future<_RestoreFixture> _openFixture(FakeServer server, TestClock clock) async {
  final home = await Directory.systemTemp.createTemp('zhixin_sync_restore');
  final filesDir = p.join(home.path, 'files');
  await Directory(filesDir).create(recursive: true);
  final dbPath = p.join(home.path, zhixinDbFileName);

  final fixture = _RestoreFixture(
    home: home,
    filesDir: filesDir,
    dbPath: dbPath,
    clock: clock,
  );
  fixture.raw = await openZhixinDatabase(path: dbPath, clock: clock.call);
  fixture.engine = RevisionEngine(clock: clock.call);
  fixture.db = GuardedDatabase(
    gate: DatabaseGate(),
    resolve: () => fixture.raw,
    revisions: fixture.engine,
  );
  fixture.revisions = RevisionService(
    db: fixture.db,
    raw: () => fixture.raw,
    engine: fixture.engine,
    clock: clock.call,
    cache: AttachmentCache(filesDir: () => filesDir),
  );

  fixture.device = await openSyncDevice(
    server,
    rig: TestRig(
      raw: fixture.raw,
      db: fixture.db,
      engine: fixture.engine,
      revisions: fixture.revisions,
      filesDir: filesDir,
    ),
    email: 'a@example.com',
    register: true,
    deviceId: 'device-a',
    clock: clock,
    home: Directory(filesDir),
  );
  fixture.dataVersions = DataVersionService(
    gate: fixture.db.gate,
    revisions: fixture.revisions,
    revisionPackages: RevisionPackageService(
      engine: fixture.engine,
      assets: fixture.engine.assets,
      schemaVersion: zhixinSchemaVersion,
      appVersion: 'test',
      clock: clock.call,
    ),
    dataPackages: DataPackageService(
      filesDir: filesDir,
      dbPath: dbPath,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
      clock: clock.call,
    ),
    restorePointStore: RestorePointStore(filesDir: filesDir, clock: clock.call),
    engine: fixture.engine,
    cache: AttachmentCache(filesDir: () => filesDir),
    connection: () => fixture.raw,
    database: () => fixture.db,
    reopen: fixture.reopen,
    resetStudyData: () async {},
    markPendingWorkInvalidated: () {},
    notifyDataChanged: () {},
    recordFailure: (error, stack, {required kind}) {},
  );
  return fixture;
}

/// 恢复之后的第一轮同步：可能要用户确认“云端会改成恢复后的内容”。
///
/// 3.4 的短期修复要求先向用户说明，再只上传差异；这一条确认与首次基线的确认
/// 是同一件事，用例按现有的 `BaselineConfirmationRequired` 处理，不要确认时
/// 直接一次同步就够。
Future<void> syncAfterRestore(SyncService sync) async {
  try {
    await sync.syncNow();
  } on BaselineConfirmationRequired {
    await sync.syncNow(confirmBaseline: true);
  }
}

/// 库里两个同步位置的一行说明；失败信息里用它说清“从哪个位置拉取”。
Future<String> syncPositions(RawDatabase raw) async {
  final rows = await raw.rawQuery(
    'SELECT name, position, blocking FROM revision_cursor ORDER BY name',
  );
  return rows.isEmpty
      ? '（没有同步位置）'
      : rows
            .map(
              (row) =>
                  '${row['name']}=${row['position']}'
                  '(blocking=${row['blocking']})',
            )
            .join('，');
}

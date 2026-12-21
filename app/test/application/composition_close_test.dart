import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/local_data_reset.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/telemetry.dart';
import '../support/test_db.dart';
import '../support/ui_harness.dart';

void main() {
  setUp(useFakeSecureStorage);

  test('close 同时遇到挂起读取、未提交写入、排队写入与两次关闭时停止接单、等活动写完、拒绝排队并关闭变更流', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_comp_close_');
    addTearDown(() => dir.delete(recursive: true));
    await disableTelemetryForTests(dir.path);

    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    final composition = AppComposition(
      clock: systemClock,
      dataVersion: dataVersion,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
    );
    await composition.initialize();

    var changesDone = false;
    final sub = composition.db.live.changes.listen(
      (_) {},
      onDone: () => changesDone = true,
    );
    addTearDown(sub.cancel);

    // 1. 安排一个永久挂起的新读者，验证关闭不会卡死在挂起读者上。
    final hungReadEntered = Completer<void>();
    final hungReadNeverCompletes = Completer<void>();
    unawaited(
      composition.gate
          .shared(() async {
            hungReadEntered.complete();
            await hungReadNeverCompletes.future;
          })
          .catchError((Object _, StackTrace _) {}),
    );
    await hungReadEntered.future;

    // 让后续测试同时覆盖“挂起读者 + 排队写者”直接关库，再单独覆盖“未提交活动写入 + 排队写者 + 两次关闭”。
    final firstQueuedWrite = composition.db.runWrite((txn, _) async {
      await insertRow(txn, 'tag', {
        'id': 'queued-under-hung-read',
        'name': '不应写入',
        'created_at': '2026-12-01T10:00:00',
        'updated_at': '2026-12-01T10:00:00',
      });
    });
    await Future<void>.delayed(const Duration(milliseconds: 10));

    final firstQueuedCheck = expectLater(
      firstQueuedWrite,
      throwsA(isA<StateError>()),
    );
    final closeA1 = composition.close();
    final closeA2 = composition.close();
    expect(identical(closeA1, closeA2), isTrue);
    await firstQueuedCheck;
    await Future.wait([closeA1, closeA2]);
    expect(changesDone, isTrue);

    // 2. 重新打开一个新组合，验证未提交活动写入、排队写入与两次关闭并行。
    final dir2 = await Directory.systemTemp.createTemp('zhixin_comp_active_');
    addTearDown(() async {
      if (await dir2.exists()) await dir2.delete(recursive: true);
    });
    await disableTelemetryForTests(dir2.path);
    final spaces2 = AppSpaces(
      AppPaths(dir2.path, cacheDir: p.join(dir2.path, 'cache')),
    );
    await spaces2.open(AppSpaces.local);
    final dv2 = ValueNotifier(0);
    addTearDown(dv2.dispose);
    final comp2 = AppComposition(
      clock: systemClock,
      dataVersion: dv2,
      networkAllowedSource: () => false,
      spaces: spaces2,
      spaceId: AppSpaces.local,
    );
    addTearDown(comp2.close);
    await comp2.initialize();

    var changes2Done = false;
    final sub2 = comp2.db.live.changes.listen(
      (_) {},
      onDone: () => changes2Done = true,
    );
    addTearDown(sub2.cancel);

    final activeEntered = Completer<void>();
    final releaseActive = Completer<void>();
    var queuedTouchedDb = false;
    final activeWrite = comp2.db.runWrite((txn, _) async {
      await insertRow(txn, 'tag', {
        'id': 'goal-active-before-close',
        'name': '活动事务应提交',
        'is_pinned': 1,
        'created_at': '2026-12-01T10:00:00',
        'updated_at': '2026-12-01T10:00:00',
      });
      activeEntered.complete();
      await releaseActive.future;
    });
    await activeEntered.future;

    final queuedWrite = comp2.db.runWrite((txn, _) async {
      queuedTouchedDb = true;
    });
    final queuedRead = comp2.gate.shared(() async {
      queuedTouchedDb = true;
    });
    final queuedWriteCheck = expectLater(
      queuedWrite,
      throwsA(isA<StateError>()),
    );
    final queuedReadCheck = expectLater(queuedRead, throwsA(isA<StateError>()));
    await Future<void>.delayed(const Duration(milliseconds: 10));

    final close1 = comp2.close();
    final close2 = comp2.close();
    await queuedWriteCheck;
    await queuedReadCheck;
    expect(queuedTouchedDb, isFalse);

    // 新请求直接被拒绝，活动写入仍需等它完成才能关库。
    await expectLater(
      comp2.gate.exclusive(() async {}),
      throwsA(isA<StateError>()),
    );

    var closeFinished = false;
    unawaited(close1.then((_) => closeFinished = true));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(closeFinished, isFalse, reason: '未提交的活动事务结束前不得提前关库');

    releaseActive.complete();
    await activeWrite;
    await Future.wait([close1, close2]);
    expect(changes2Done, isTrue);

    // 重开验证活动事务明确落库，排队写者没有碰过库。
    final dv3 = ValueNotifier(0);
    addTearDown(dv3.dispose);
    final verifyComp = AppComposition(
      clock: systemClock,
      dataVersion: dv3,
      networkAllowedSource: () => false,
      spaces: spaces2,
      spaceId: AppSpaces.local,
    );
    await verifyComp.initialize();
    addTearDown(verifyComp.close);
    final goals = await verifyComp.tasks.goals();
    expect(goals.map((g) => g.id), ['goal-active-before-close']);
  });

  test('初始化在创建账号与 AI 服务后失败时，重试前释放半途建好的服务并阻止旧回调执行', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_partial_init_');
    addTearDown(() => dir.delete(recursive: true));
    await disableTelemetryForTests(dir.path);

    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    final dbPath = spaces.pathsFor(AppSpaces.local).dbPath;
    await Directory(dbPath).create(recursive: true);

    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    final comp = AppComposition(
      clock: systemClock,
      dataVersion: dataVersion,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
    );
    addTearDown(comp.close);

    // 第一次初始化：账号与 AI 服务已在开库前建出，开库因同名目录占住失败。
    await expectLater(comp.initialize(), throwsA(anything));
    expect(comp.initialized, isFalse);

    // 清掉半途残留后移除占位目录，再次初始化可以干净成功。
    await comp.discardPartialInitialization();
    await Directory(dbPath).delete(recursive: true);
    await comp.initialize();
    expect(comp.initialized, isTrue);
    expect(comp.account.disposed, isFalse);
  });

  test('初始化进行中关闭时先等初始化收尾，旧装配不再打开库或启动维护', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_init_close_');
    addTearDown(() => dir.delete(recursive: true));
    await disableTelemetryForTests(dir.path);

    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    final openEntered = Completer<void>();
    final releaseOpen = Completer<void>();
    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    final composition = AppComposition(
      clock: systemClock,
      dataVersion: dataVersion,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
      databaseOpener: (path, clock) async {
        if (!openEntered.isCompleted) openEntered.complete();
        await releaseOpen.future;
        return openZhixinDatabase(path: path, clock: clock);
      },
    );
    addTearDown(composition.close);

    final initializing = composition.initialize();
    await openEntered.future;

    var closed = false;
    final closing = composition.close().then((_) => closed = true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(closed, isFalse, reason: '初始化结束前关闭不能先完成');

    releaseOpen.complete();
    await initializing;
    await closing;
    expect(closed, isTrue);
    expect(composition.initialized, isFalse);
    expect(composition.account.disposed, isTrue);
    expect(composition.gate.closed, isTrue);
    await expectLater(
      composition.db.rawQuery('SELECT 1'),
      throwsA(isA<StateError>()),
    );
  });

  test('关闭等待在途附件清理结束，不提前关库', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_cleanup_close_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await disableTelemetryForTests(dir.path);
    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    final composition = AppComposition(
      clock: systemClock,
      dataVersion: dataVersion,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
    );
    await composition.initialize();

    // 占住一次写入，让附件清理的共享访问排在它后面，模拟关库时清理仍在跑。
    final entered = Completer<void>();
    final release = Completer<void>();
    final holding = composition.db.runWrite((txn, _) async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final cleanup = composition.maintenance.maintainAttachments();

    var closed = false;
    final closing = composition.close().then((_) => closed = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(closed, isFalse, reason: '在途附件清理结束前不得关库');

    release.complete();
    await holding;
    await cleanup;
    await closing;
    expect(closed, isTrue);
    expect(composition.gate.closed, isTrue);
  });

  test('清空数据删除失败时仍重建空库，连接不停在空', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_reset_failure_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await disableTelemetryForTests(dir.path);

    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    var opened = 0;
    final composition = AppComposition(
      clock: systemClock,
      dataVersion: dataVersion,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
      databaseOpener: (path, clock) {
        opened++;
        return openTestDb();
      },
    );
    addTearDown(composition.close);
    await composition.initialize();

    // 用同名目录占住主库路径：主库删除一定失败，装配仍应重建并打开空库。
    final dbPath = spaces.pathsFor(AppSpaces.local).dbPath;
    await Directory(dbPath).create(recursive: true);

    await expectLater(
      composition.resetAllData(),
      throwsA(isA<LocalDataResetFailure>()),
    );

    expect(opened, 2, reason: '删除失败之后仍然重新打开了一次');
    final probe = await composition.db.rawQuery('SELECT 1 AS n');
    expect(probe, isNotEmpty, reason: '连接不能停在空');
    expect(await composition.tasks.goals(), isEmpty);
    expect(composition.gate.closed, isFalse);
  });
}

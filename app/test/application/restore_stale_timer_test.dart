import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/guarded_database.dart';
import 'package:zhixin/data/db/root_zone.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/direct_vector_store.dart';
import '../support/fake_server.dart';
import '../support/memory_vector_index.dart';
import '../support/telemetry.dart';
import '../support/ui_harness.dart';

/// 让下一次同步推送停在“请求已经发出、回执还没有回来”的位置。
class _HeldPushClient extends http.BaseClient {
  _HeldPushClient(this._inner);

  final http.Client _inner;
  final Completer<void> pushStarted = Completer<void>();
  final Completer<void> _release = Completer<void>();
  bool holdPush = false;

  void releasePush() {
    if (!_release.isCompleted) _release.complete();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (holdPush && request.url.path == '/v2/sync/push') {
      holdPush = false;
      if (!pushStarted.isCompleted) pushStarted.complete();
      await _release.future;
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

void main() {
  setUp(useFakeSecureStorage);

  test('暂停恢复期间触发上一轮提交定时器会等待换库完成并使旧代刷新失效', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_restore_timer_');
    addTearDown(() => dir.delete(recursive: true));

    final oldPath = p.join(dir.path, 'old.db');
    final newPath = p.join(dir.path, 'new.db');
    var currentRaw = await openZhixinDatabase(path: oldPath);
    final gate = DatabaseGate();
    final db = GuardedDatabase(gate: gate, resolve: () => currentRaw);
    addTearDown(() async {
      await db.close(permanent: true);
    });

    final oldTasks = TaskRepository(db);
    final oldMaterials = MaterialRepository(db);
    final goalA = await oldTasks.createGoal(title: '旧目标');
    final matA = await oldMaterials.create(title: '旧讲义', goalId: goalA);

    late Zone commitZone;
    db.onCommitted = (_) {
      commitZone = Zone.current;
    };
    await oldMaterials.addPage(
      materialId: matA,
      pageNo: 1,
      content: '旧库高斯消元法笔记',
    );
    // onCommitted 在最外层写锁释放后执行，不应再持有门权限。
    commitZone.run(() {
      expect(gate.holdsExclusive, isFalse);
      expect(gate.holdsShared, isFalse);
    });

    // 也捕获一个在独占写入内创建的定时器区，验证退出独占后凭据失效。
    late Zone exclusiveZone;
    await gate.exclusive(() async {
      exclusiveZone = Zone.current;
      expect(gate.holdsExclusive, isTrue);
    });
    exclusiveZone.run(() {
      expect(gate.holdsExclusive, isFalse);
    });

    var currentEpoch = 0;
    const spec = textOnlyModelSpec;
    final memoryIndex = MemoryVectorIndex(spec);
    var openerCalls = 0;
    final index = SearchIndexService(
      repository: EvidenceRepository(db),
      indexPath: dir.path,
      epoch: () async => '$currentEpoch',
      storeOpener: (_) async {
        openerCalls++;
        return DirectVectorStore(memoryIndex);
      },
      networkAllowed: () => false,
    );
    addTearDown(index.close);

    // 预先准备新库文件（含恢复后的新数据）。
    final prepRaw = await openZhixinDatabase(path: newPath);
    await TaskRepository(prepRaw).createGoal(title: '新目标');
    final newMat = await MaterialRepository(prepRaw).create(title: '恢复讲义');
    await MaterialRepository(prepRaw)
        .addPage(materialId: newMat, pageNo: 1, content: '恢复后特征值分解讲义');
    await prepRaw.close();

    final restoreEntered = Completer<void>();
    final resumeRestore = Completer<void>();

    // 用可控完成的异步任务暂停恢复流程（持有独占门锁）。
    final restoreFuture = gate.exclusive(() async {
      await index.release();
      restoreEntered.complete();
      await resumeRestore.future;

      await db.close();
      currentRaw = await openZhixinDatabase(path: newPath);
      currentEpoch++;
      db.connectionReplaced();
      index.invalidatePending();
    });
    await restoreEntered.future;

    // 在恢复暂停期间触发上一轮提交留下的旧定时器（分别走提交后区与旧独占定时器区）。
    final staleResultCompleter = Completer<IndexRefreshResult>();
    exclusiveZone.run(() {
      runWithRealAsync(() {
        Timer(Duration.zero, () async {
          staleResultCompleter.complete(await index.refresh());
        });
        return Future<void>.value();
      });
    });

    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(openerCalls, 0, reason: '等待换库期间不得提前打开向量存储');
    expect(staleResultCompleter.isCompleted, isFalse, reason: '旧定时器任务必须等待恢复完成');

    // 放行恢复换库。
    resumeRestore.complete();
    await restoreFuture;

    final staleResult = await staleResultCompleter.future;
    final oldKey = EvidenceId.materialPage(matA, 1).value;
    final newKey = EvidenceId.materialPage(newMat, 1).value;
    expect(staleResult.failure, IndexFailure.cancelled);
    expect(
      memoryIndex.indexedSources([oldKey]),
      isEmpty,
      reason: '旧代次刷新失效，不得把旧库数据写入恢复后的索引',
    );

    // 新一代刷新只看到恢复后的新库内容。
    final fresh = await index.refresh();
    expect(fresh.failure, IndexFailure.none);
    expect(memoryIndex.indexedSources([newKey]), isNotEmpty);
    expect(memoryIndex.indexedSources([oldKey]), isEmpty);
  });

  test('AppMaintenance 旧代定时器撞上换库持锁时先等待再按新代次放弃执行', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_maint_epoch_');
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
    addTearDown(composition.close);
    await composition.initialize();

    final goalId = await composition.tasks.createGoal(title: '待清空目标');
    final matId = await composition.materials.create(
      title: '旧材料',
      goalId: goalId,
    );
    await insertRow(composition.db, 'material_page', {
      'id': 'page-1',
      'material_id': matId,
      'page_no': 1,
      'content': '不应在新代次下重新索引的旧正文',
      'created_at': '2026-12-01T10:00:00',
      'updated_at': '2026-12-01T10:00:00',
    });

    final scheduledEpoch = composition.operationEpoch;
    final pauseEntered = Completer<void>();
    final pauseRelease = Completer<void>();
    final gatePause = composition.gate.exclusive(() async {
      pauseEntered.complete();
      await pauseRelease.future;
    });
    await pauseEntered.future;

    // 先触发上一代遗留定时器的刷新动作，紧接着发起清库换代。
    final staleTask = composition.maintenance.refreshSearchIndexNowAndWait(
      expectedEpoch: scheduledEpoch,
    );
    final resetTask = composition.resetAllData();

    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(
      composition.operationEpoch,
      scheduledEpoch,
      reason: '换库排队中尚未完成时，旧任务仍在等待门锁',
    );

    pauseRelease.complete();
    await gatePause;
    await resetTask;
    await staleTask;

    expect(composition.operationEpoch, greaterThan(scheduledEpoch));
    expect(
      await composition.materials.list(),
      isEmpty,
      reason: '清库换库已完成，旧定时器等待结束后因代次不匹配放弃刷新',
    );
  });

  test('清空本机记录与在途同步轮互斥，换库之后旧一轮不再写入', () async {
    final dir = await Directory.systemTemp.createTemp(
      'zhixin_reset_sync_race_',
    );
    addTearDown(() => dir.delete(recursive: true));
    await disableTelemetryForTests(dir.path);

    final fake = FakeServer();
    final client = _HeldPushClient(fake.client);
    addTearDown(client.close);

    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    await DevicePreferencesStore(filesDir: dir.path)
        .setServerBaseUrl('http://server.test');

    final seed = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: fake.client,
    );
    addTearDown(seed.dispose);
    await seed.register(
      identifier: 'reset-race@example.com',
      password: 'password123',
      code: '123456',
      deviceName: 'seed',
    );

    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    final composition = AppComposition(
      clock: systemClock,
      dataVersion: dataVersion,
      networkAllowedSource: () => true,
      spaces: spaces,
      spaceId: AppSpaces.local,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: client),
    );
    addTearDown(composition.close);
    // 用例中途失败时先放行挂起的推送，否则关闭装配会一直等在途一轮。
    addTearDown(client.releasePush);
    await composition.initialize();
    await composition.account.login(
      identifier: 'reset-race@example.com',
      password: 'password123',
    );
    // 关掉自动同步，只留这一轮手动同步，排除后台排期的干扰。
    await composition.account.setAutoSync(false);

    final sync = composition.sync!;
    await composition.tasks.createGoal(title: '已推基线');
    await sync.syncNow(confirmBaseline: true);
    await composition.tasks.createGoal(title: '在途待推');

    client.holdPush = true;
    final round = sync.syncNow();
    await client.pushStarted.future;

    final epochBefore = composition.operationEpoch;
    var resetDone = false;
    final reset = composition.resetAllData().whenComplete(
      () => resetDone = true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(resetDone, isFalse, reason: '在途一轮结束之前不得开始换库');
    expect(composition.operationEpoch, epochBefore, reason: '换库尚未开始');
    expect(await composition.tasks.goals(), isNotEmpty, reason: '旧库仍有记录');

    client.releasePush();
    await round;
    await reset;

    expect(composition.operationEpoch, greaterThan(epochBefore));
    expect(await composition.tasks.goals(), isEmpty, reason: '清空之后旧一轮不得把记录写回来');
    expect(await sync.repo.cursor(), (
      lastSeq: 0,
      generation: 0,
    ), reason: '清空之后不得留下旧一轮的游标');
    expect(await sync.repo.pendingCount(), 0);
  });
}

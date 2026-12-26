// 接收云端整库期间的锁范围（ADR-0126）。
//
// 导出与保存备份在停写区里完成，拉取候选库放在锁外，换库前复核本机业务行
// 是否被改过。用例用假服务端把拉取卡在可控时刻，核对中途读取不被阻塞、写入
// 会让这次接收放弃、未写入时按云端整库替换。

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/fake_server.dart';
import '../support/telemetry.dart';
import '../support/ui_harness.dart';

class _ReceiveRig {
  _ReceiveRig(this.composition, this.server, this.userId);

  final AppComposition composition;
  final FakeServer server;
  final String userId;

  SyncService get sync => composition.sync!;

  Future<List<String>> memoryIds() async => [
    for (final row in await composition.db.rawQuery(
      'SELECT id FROM memory ORDER BY id',
    ))
      row['id']! as String,
  ];

  /// 先在本机写入两条记忆并完成首轮同步，建立世代 1 与游标。
  Future<void> seedAndSync() async {
    await composition.memories.create(id: 'keep', content: '保留的记忆');
    await composition.memories.create(id: 'gone', content: '会被云端替换的记忆');
    await sync.syncNow(confirmBaseline: true);
  }

  /// 模拟另一台设备以恢复后的整库重建云端：世代推进到 2，只剩一条记录。
  Future<RebaselineConfirmation> switchCloudToSecondGeneration() async {
    final keep = await sync.repo.rowPayload('memory', 'keep');
    server.v2Generations[userId] = 2;
    server.v2Rows[userId] = {
      'memory|keep': {
        'table_name': 'memory',
        'row_id': 'keep',
        'server_seq': 1,
        'updated_at': keep!['updated_at'],
        'payload': keep,
      },
    };
    server.v2Heads[userId] = 1;
    return sync.prepareRebaseline();
  }

  /// 让下一次拉取停在可控时刻，返回进入拉取的信号与放行句柄。
  ({Future<void> entered, Completer<void> release}) pausePull() {
    final entered = Completer<void>();
    final release = Completer<void>();
    server.onPull = () async {
      if (entered.isCompleted) return;
      entered.complete();
      await release.future;
    };
    return (entered: entered.future, release: release);
  }
}

Future<_ReceiveRig> _openRig() async {
  final server = FakeServer();
  final dir = await Directory.systemTemp.createTemp('zhixin_receive_');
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
    networkAllowedSource: () => true,
    spaces: spaces,
    spaceId: AppSpaces.local,
    serverClientFactory: (baseUrl) =>
        ServerClient(baseUrl: baseUrl, httpClient: server.client),
  );
  addTearDown(() async {
    await composition.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  await composition.initialize();
  await composition.account.setServerBaseUrl('http://server.test');
  final user = await composition.account.register(
    identifier: 'receive@example.com',
    password: 'password123',
    code: '123456',
  );
  // 关掉自动同步，避免启动时排下的定时器在用例中途插入一轮同步。
  await composition.account.setAutoSync(false);
  final rig = _ReceiveRig(composition, server, user.session!.userId);
  await rig.seedAndSync();
  return rig;
}

void main() {
  setUp(useFakeSecureStorage);

  test('接收拉取期间读取不排队，写入会让这次接收放弃并保留本机', () async {
    final rig = await _openRig();
    final lastSuccess = await rig.sync.repo.lastSyncedAt();
    final confirmation = await rig.switchCloudToSecondGeneration();
    final pause = rig.pausePull();
    final receiving = rig.sync.receiveCloud!(
      confirmation,
      (bytes) async => true,
    );
    await pause.entered.timeout(const Duration(seconds: 30));

    // 拉取在临时目录进行，主库读取照常返回。
    expect(
      await rig.composition.gate
          .shared(() async => 'ok')
          .timeout(const Duration(seconds: 2)),
      'ok',
    );
    // 拉取期间允许写入；这次接收因此放弃，写入保留在旧库里。
    await rig.composition.memories.create(id: 'during', content: '接收期间写入');
    pause.release.complete();

    await expectLater(
      receiving,
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('接收期间本机数据有修改'),
        ),
      ),
    );
    expect(await rig.sync.repo.cursor(), (
      generation: 1,
      lastSeq: 2,
    ), reason: '放弃接收时不能改动本机游标');
    expect(await rig.sync.repo.lastSyncedAt(), lastSuccess);
    expect(rig.server.v2GenOf(rig.userId), 2, reason: '云端不应被本机覆盖');
    expect(await rig.memoryIds(), containsAll(['keep', 'gone', 'during']));
    expect(rig.composition.gate.idle, isTrue);
  });

  test('接收期间读取可用，未写入时按云端整库替换并更新游标', () async {
    final rig = await _openRig();
    final confirmation = await rig.switchCloudToSecondGeneration();
    final pause = rig.pausePull();
    final receiving = rig.sync.receiveCloud!(
      confirmation,
      (bytes) async => true,
    );
    await pause.entered.timeout(const Duration(seconds: 30));

    expect(
      await rig.composition.gate
          .shared(() async => 'ok')
          .timeout(const Duration(seconds: 2)),
      'ok',
    );
    pause.release.complete();

    final result = await receiving.timeout(const Duration(seconds: 30));
    expect(result, isNotNull);
    expect(await rig.sync.repo.cursor(), (
      generation: 2,
      lastSeq: 1,
    ), reason: '换库后记录云端世代与 head');
    final receivedAt = await rig.sync.repo.lastSyncedAt();
    expect(receivedAt, isNotNull, reason: '整库接收也应持久记录同步时间');
    expect((await rig.sync.status()).lastSyncedAt, receivedAt);
    expect(await rig.memoryIds(), ['keep'], reason: '以云端整库为准替换本机');
    // 换库之后不能用同一份确认再次覆盖本机，即使云端状态没有变化。
    await expectLater(
      rig.sync.receiveCloud!(confirmation, (_) async => fail('不应再次要求保存备份')),
      throwsA(isA<SyncDatabaseReplaced>()),
    );
    // 换库之后门仍可正常服务读取。
    expect(
      await rig.composition.gate
          .shared(() async => 'after')
          .timeout(const Duration(seconds: 2)),
      'after',
    );
  });
}

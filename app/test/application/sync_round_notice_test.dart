// 空白同步不再反复排期，但落库与游标更新仍要通知界面。
//
// 审查 §2.2 空同步那一行要求只由新增本机待推变更触发后续同步，游标、回执和
// 远端落库更新仍需通知相关界面。用例用装配好的 AppComposition 核对：界面按
// 表订阅的实时查询能收到远端落库与游标前进，回执出队仍经过数据库提交回调，
// 但这些提交都不会重新安排同步。

import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/app_maintenance.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/fake_server.dart';
import '../support/telemetry.dart';
import '../support/ui_harness.dart';

void main() {
  setUp(useFakeSecureStorage);

  Future<void> waitFor(
    bool Function() condition, {
    required String reason,
  }) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      if (condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('等待超时：$reason');
  }

  test('远端落库与游标回执仍通知界面订阅，但不再重新排期', () async {
    const stamp = '2026-12-21T02:00:00.000Z';
    final dir = await Directory.systemTemp.createTemp('zhixin_round_notice_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await disableTelemetryForTests(dir.path);

    final server = FakeServer();
    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    await DevicePreferencesStore(filesDir: dir.path)
        .setServerBaseUrl('http://server.test');
    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);

    final seed = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    addTearDown(seed.dispose);
    await seed.register(
      identifier: 'round-notice@example.com',
      password: 'password123',
      code: '123456',
      deviceName: 'seed',
    );

    final comp = AppComposition(
      clock: systemClock,
      dataVersion: dataVersion,
      networkAllowedSource: () => true,
      spaces: spaces,
      spaceId: AppSpaces.local,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    addTearDown(comp.close);
    await comp.initialize();
    await comp.account.login(
      identifier: 'round-notice@example.com',
      password: 'password123',
    );
    final sync = comp.sync!;
    // 空库首连：建立世代与游标，此时没有业务行落库。
    await sync.syncNow();

    // 界面订阅：目标列表与同步游标都按表订阅，远端写入与游标前进要能收到。
    final goalCounts = <int>[];
    final goals = comp.db
        .watch(
          tables: {'learning_goal'},
          read: () async {
            final rows = await comp.db.rawQuery(
              'SELECT COUNT(*) AS total FROM learning_goal',
            );
            return (rows.single['total']! as int);
          },
        )
        .listen(goalCounts.add);
    addTearDown(goals.cancel);
    final cursors = <String?>[];
    final cursor = comp.db
        .watch(
          tables: {'app_meta'},
          read: () async {
            final rows = await comp.db.rawQuery(
              "SELECT value FROM app_meta WHERE key = 'sync_last_seq'",
            );
            return rows.isEmpty ? null : rows.single['value'] as String?;
          },
        )
        .listen(cursors.add);
    addTearDown(cursor.cancel);
    await waitFor(() => goalCounts.isNotEmpty, reason: '目标订阅出现首读');
    expect(goalCounts.last, 0);

    // 另一端新增一行：本机拉取落库后，订阅目标表的界面收到更新。
    final id = (await comp.account.snapshot()).session!.userId;
    server.v2Heads[id] = 1;
    server.v2Rows[id] = {
      'learning_goal|remote': {
        'table_name': 'learning_goal',
        'row_id': 'remote',
        'server_seq': 1,
        'updated_at': stamp,
        'payload': {
          'id': 'remote',
          'title': '另一端新增的目标',
          'target_date': null,
          'created_at': stamp,
          'updated_at': stamp,
          'deleted_at': null,
        },
      },
    };
    await sync.syncNow();
    await waitFor(
      () =>
          goalCounts.isNotEmpty &&
          goalCounts.last == 1 &&
          cursors.isNotEmpty &&
          cursors.last == '1',
      reason: '远端落库与游标前进要推给订阅方',
    );
    expect(await sync.repo.rowPayload('learning_goal', 'remote'), isNotNull);
    expect(goalCounts.last, 1, reason: '远端落库要通知订阅目标表的界面');
    expect(cursors.last, '1', reason: '拉取推进的游标也要通知订阅方');

    // 本机新增一行再推送：回执出队只写队列与游标，不再排下一轮。
    await comp.tasks.createGoal(title: '本机新增目标');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await pumpEventQueue();
    final committed = <Set<String>>[];
    comp.db.onCommitted = committed.add;
    await sync.syncNow();
    await waitFor(
      () => committed.any((tables) => tables.contains('sync_outbox')),
      reason: '回执出队要经过提交回调',
    );

    expect(await sync.repo.pendingCount(), 0);
    for (final tables in committed) {
      expect(
        AppMaintenance.shouldScheduleSync(tables),
        isFalse,
        reason: '游标与回执的提交不应重新安排同步：$tables',
      );
    }
  });
}

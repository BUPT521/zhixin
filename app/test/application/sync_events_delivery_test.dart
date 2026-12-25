import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_event_watcher.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

/// 同一账号的两台设备共用假服务。只给接收端开通知，推送和拉取沿用现有契约。
class _Cloud extends http.BaseClient {
  final server = FakeServer();
  late final transport = server.client;
  final connected = Completer<void>();
  late String userId;
  StreamController<List<int>>? subscriber;

  void notify() {
    final data = jsonEncode({
      'generation': server.v2GenOf(userId),
      'head': server.v2HeadOf(userId),
    });
    subscriber?.add(utf8.encode('event: sync\ndata: $data\n\n'));
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path == '/v2/sync/events') {
      final channel = subscriber = StreamController<List<int>>();
      unawaited(
        (request as http.AbortableRequest).abortTrigger!.then((_) async {
          if (identical(subscriber, channel)) subscriber = null;
          await channel.close();
        }),
      );
      notify();
      if (!connected.isCompleted) connected.complete();
      return http.StreamedResponse(
        channel.stream,
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    }
    final response = await transport.send(request);
    if (request.url.path == '/v2/sync/push' && response.statusCode == 200) {
      notify();
    }
    return response;
  }
}

void main() {
  test('两端独立本机库，前台收到事件后自动落库，后台错过的提交由重连首帧补齐', () async {
    final cloud = _Cloud();
    addTearDown(cloud.transport.close);
    final failures = <Object>[];
    Future<({TestRig rig, SyncService sync})> device(bool first) async {
      final rig = await openTestRig();
      addTearDown(rig.close);
      final account = AccountService(
        store: AccountStore(MemorySecretStore()),
        devicePreferences: DevicePreferencesStore(filesDir: rig.filesDir),
        syncPreferences: SyncPreferencesStore(filesDir: rig.filesDir),
        clientFactory: (baseUrl) =>
            ServerClient(baseUrl: baseUrl, httpClient: cloud),
      );
      addTearDown(account.dispose);
      await account.setServerBaseUrl('https://server.test');
      const name = 'events@example.com';
      if (first) {
        final signedIn = await account.register(
          identifier: name,
          password: 'password123',
          code: '123456',
        );
        cloud.userId = signedIn.session!.userId;
      } else {
        await account.login(identifier: name, password: 'password123');
      }
      await account.setAutoSync(true);
      final sync = SyncService(
        account: account,
        database: rig.db,
        assets: rig.assets,
        cache: rig.cache,
        clock: systemClock,
        recordFailure: (error, _, {required kind}) => failures.add(error),
      );
      addTearDown(sync.close);
      await sync.syncNow();
      return (rig: rig, sync: sync);
    }

    final phone = await device(true), tablet = await device(false);
    final watcher = SyncEventWatcher(tablet.sync)..setActive(true);
    addTearDown(watcher.dispose);
    await cloud.connected.future.timeout(const Duration(seconds: 5));
    Future<void> push(String id) async {
      const stamp = '2026-12-20T01:02:03.000Z';
      await phone.rig.transactions.run(
        (tx) => tx.insertValues('tag', {
          'id': id,
          'name': id,
          'created_at': stamp,
          'updated_at': stamp,
        }),
      );
      await phone.sync.syncNow();
    }

    Future<SyncProgress?> nextRound() => tablet.sync.progressEvents
        .firstWhere((event) => event == null)
        .timeout(const Duration(seconds: 8));

    final firstRound = nextRound();
    await push('online');
    await firstRound;
    expect(
      (await tablet.sync.repo.rowPayload('tag', 'online'))?['name'],
      'online',
    );
    watcher.setActive(false);
    await push('background');
    expect(await tablet.sync.repo.rowPayload('tag', 'background'), isNull);
    final next = nextRound();
    watcher.setActive(true);
    await next;
    expect(
      (await tablet.sync.repo.rowPayload('tag', 'background'))?['name'],
      'background',
    );
    expect(await tablet.sync.repo.cursor(), await phone.sync.repo.cursor());
    expect(await tablet.sync.repo.pendingCount(), 0);
    expect(failures, isEmpty);
  });
}

// 同步服务的入口守卫与状态字段：撤回同意、暂停、关闭、重复进入与过期确认。
//
// 自动同步与手动同步共用一个入口：没同意联网、正在暂停、已经关闭或上一轮还没
// 结束时，新的同步请求要立刻说明原因，而不是排队或重新发请求；用户确认重建云端
// 之后如果换了账号或实例，那份确认也不再作数。状态面板读到的首推中断、待确认
// 恢复与冲突条数都由同一份本机记录与内存状态拼出。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

void main() {
  const email = 'sync-guards@example.com';
  const password = 'password123';
  DateTime clock() => DateTime.utc(2026, 12, 22, 10);

  late FakeServer server;
  late Directory dir;
  late AccountService account;
  late DevicePreferencesStore devicePreferences;
  late SyncPreferencesStore syncPreferences;

  Future<void> signIn() =>
      account.register(identifier: email, password: password, code: '123456');

  Future<SyncService> openSync({
    bool pullOnly = false,
    bool Function()? networkAllowed,
    List<({Object error, String kind})>? failures,
  }) async {
    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: rig.cache,
      clock: clock,
      pullOnly: pullOnly,
      networkAllowed: networkAllowed,
      recordFailure: (error, stack, {required String kind}) =>
          failures?.add((error: error, kind: kind)),
    );
    addTearDown(sync.close);
    return sync;
  }

  setUp(() async {
    server = FakeServer();
    dir = await Directory.systemTemp.createTemp('zhixin_sync_guards');
    devicePreferences = DevicePreferencesStore(filesDir: dir.path);
    syncPreferences = SyncPreferencesStore(filesDir: dir.path);
    account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: syncPreferences,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('撤回网络同意、暂停与关闭之后，同步入口立刻拒绝且不发请求', () async {
    await signIn();
    var allowed = true;
    final guarded = await openSync(networkAllowed: () => allowed);

    allowed = false;
    await expectLater(guarded.syncNow(), throwsA(isA<SyncNetworkDisabled>()));
    await expectLater(
      guarded.prepareRebaseline(),
      throwsA(isA<SyncNetworkDisabled>()),
    );
    await expectLater(
      guarded.retryConflicts(),
      throwsA(isA<SyncNetworkDisabled>()),
    );
    expect(await guarded.verifyAssets(), 0);
    await guarded.refreshDevices();
    expect(server.syncDeviceHeaders, isEmpty, reason: '撤回同意后不发出同步请求');

    allowed = true;
    await guarded.withSyncPaused(() async {
      await expectLater(guarded.syncNow(), throwsA(isA<SyncIdentityChanged>()));
      await expectLater(
        guarded.retryConflicts(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            '同步已暂停，请稍后再试',
          ),
        ),
      );
    });

    await guarded.close();
    await expectLater(
      guarded.ignoreConflicts(),
      throwsA(isA<SyncIdentityChanged>()),
    );
    await expectLater(
      guarded.retryConflicts(),
      throwsA(isA<SyncIdentityChanged>()),
    );
    await expectLater(
      guarded.prepareRebaseline(),
      throwsA(isA<SyncIdentityChanged>()),
    );
    expect(await guarded.verifyAssets(), 0);
  });

  test('上一轮还没结束时再点同步会立刻说明，不再发一轮', () async {
    await signIn();
    final sync = await openSync();
    final gate = Completer<void>();
    server.onHead = () => gate.future;

    final first = sync.syncNow();
    for (var round = 0; round < 200 && !sync.syncing; round++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(sync.syncing, isTrue);
    await expectLater(
      sync.syncNow(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          '已有同步任务正在进行',
        ),
      ),
    );
    expect((await sync.status()).syncing, isTrue, reason: '状态面板据此显示同步进行中');

    server.onHead = null;
    gate.complete();
    final result = await first;
    expect(result.changed, isFalse, reason: '两端都没有内容时只是一轮空同步');
    expect(sync.syncing, isFalse);
  });

  test('确认重建云端之后换了账号，那份确认不再作数', () async {
    await signIn();
    final sync = await openSync();
    final confirmation = await sync.prepareRebaseline();
    expect(confirmation.epoch, account.identityEpoch);

    // 退出登录再换一个账号：身份代次变了，旧确认不能用来重建新账号的云端。
    await account.logout();
    await account.register(
      identifier: 'sync-guards-2@example.com',
      password: password,
      code: '123456',
    );
    await expectLater(
      sync.confirmRestore(confirmation),
      throwsA(isA<SyncIdentityChanged>()),
    );
  });

  test('没有待确认的恢复时不能直接确认恢复，只拉取库拒绝上传本机记录', () async {
    await signIn();
    final sync = await openSync();
    final confirmation = await sync.prepareRebaseline();
    await expectLater(
      sync.confirmRestore(confirmation),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          '恢复后请先确认重建云端',
        ),
      ),
    );

    // 接收库的本机没有待推记录时可以拉取；有记录时拒绝上传。
    final receiving = await openSync(pullOnly: true);
    expect((await receiving.syncNow(confirmBaseline: true)).changed, isFalse);

    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final writing = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: rig.cache,
      clock: clock,
      pullOnly: true,
      recordFailure: (error, stack, {required String kind}) {},
    );
    addTearDown(writing.close);
    await rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'local', 'name': '本机标签'}),
    );
    await expectLater(
      writing.syncNow(confirmBaseline: true),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          '接收库不能上传数据',
        ),
      ),
    );
  });

  test('状态面板给出首推中断、待确认恢复与服务端位置，失败时写回说明', () async {
    final sync = await openSync();
    final signedOut = await sync.status();
    expect(signedOut.signedIn, isFalse);
    expect(signedOut.needsBootstrap, isTrue);
    expect(signedOut.baselineNeedsConfirmation, isFalse);
    expect(signedOut.firstPushInterrupted, isFalse);
    expect(signedOut.restoreNeedsConfirmation, isFalse);
    expect(signedOut.lastSyncedAt, isNull);
    expect(signedOut.conflictReason, isNull);
    expect(signedOut.conflictsTruncated, isFalse);

    await expectLater(sync.syncNow(), throwsA(isA<AccountSignedOut>()));
    final failed = await sync.status();
    expect(failed.lastError, contains('还没有登录'));
    expect(failed.serverHead, isNull);

    await signIn();
    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final working = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: rig.cache,
      clock: clock,
      recordFailure: (error, stack, {required String kind}) {},
    );
    addTearDown(working.close);
    await rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'local', 'name': '本机标签'}),
    );

    // 首推登记过但游标还没落下：重启之后云端已有行仍要继续上传本机记录。
    await working.repo.queueBaseline(() {});
    final interrupted = await working.status();
    expect(interrupted.firstPushInterrupted, isTrue);
    expect(interrupted.baselineNeedsConfirmation, isTrue);
    expect(interrupted.needsBootstrap, isTrue);
    expect(interrupted.pendingCommits, 1);
    expect(interrupted.accountLabel, email);

    await working.repo.markRestored();
    final restored = await working.status();
    expect(restored.restoreNeedsConfirmation, isTrue);
    expect(restored.pendingCommits, 0);
    expect(restored.firstPushInterrupted, isFalse);
    expect(
      restored.baselineNeedsConfirmation,
      isTrue,
      reason: '换库之后本机还有业务行，仍要先确认首次同步',
    );

    // 另一份干净的本机库：确认首次同步之后上传，再读一次状态。
    final second = await openTestRig(clock: clock);
    addTearDown(second.close);
    final syncing = SyncService(
      account: account,
      database: second.db,
      assets: second.assets,
      cache: second.cache,
      clock: clock,
      recordFailure: (error, stack, {required String kind}) {},
    );
    addTearDown(syncing.close);
    await second.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'second', 'name': '第二条'}),
    );
    final done = await syncing.syncNow(confirmBaseline: true);
    expect(done.changed, isTrue);
    expect(done.pushedCommits, 1);
    expect(done.pulledCommits, 1);
    final synced = await syncing.status();
    expect(synced.signedIn, isTrue);
    expect(synced.needsBootstrap, isFalse);
    expect(synced.firstPushInterrupted, isFalse);
    expect(synced.restoreNeedsConfirmation, isFalse);
    expect(synced.serverHead, 1);
    expect(synced.lastSyncedAt, DateTime.utc(2026, 12, 22, 10));
    expect(synced.pendingCommits, 0);
    expect(synced.lastError, isNull);
  });

  test('同步异常原样抛给调用方，状态不保留底层异常细节', () async {
    await signIn();
    final sync = await openSync();
    await sync.syncNow(confirmBaseline: true);
    server.putSyncedTag((await account.snapshot()).session!.userId);
    for (final error in [
      StateError('数据库查询失败，内部查询参数'),
      const FormatException('同步字段异常', '原始记录内容'),
    ]) {
      server.onPull = () => Future<void>.error(error);
      await expectLater(sync.syncNow(), throwsA(same(error)));
      expect((await sync.status()).lastError, '同步没有完成，已接收的记录仍可使用。请重试。');
    }
    server.onPull = null;
    await sync.syncNow();
    expect((await sync.status()).lastError, isNull);
  });

  test('设备名册读取失败时，普通读取抛出，摘要读取记诊断后继续', () async {
    await signIn();
    final failures = <({Object error, String kind})>[];
    final sync = await openSync(failures: failures);
    server.deviceListFailures = 1;
    await expectLater(
      sync.refreshDevices(),
      throwsA(
        isA<ServerProblem>().having((error) => error.status, 'status', 503),
      ),
    );
    expect(sync.devices, isEmpty);

    server.deviceListFailures = 1;
    await sync.refreshDevices(bestEffort: true);
    expect(failures.single.kind, 'sync_roster');
    expect(sync.devices, isEmpty, reason: '读不到名册时沿用上一次的结果');

    await sync.refreshDevices(bestEffort: true);
    expect(sync.devices.single.deviceId, await account.deviceId());
    expect(sync.devices.single.alias, isEmpty);

    await sync.renameDevice(sync.devices.single.deviceId, ' 书房电脑 ');
    expect(sync.devices.single.trimmedAlias, '书房电脑');
    expect(sync.devices.single.deviceId, await account.deviceId());

    // 登录已经失效时不能把会话失效当成名册故障吞掉。
    await account.logout();
    await expectLater(
      sync.refreshDevices(bestEffort: true),
      throwsA(isA<AccountSignedOut>()),
    );
  });

  test('同步状态里的异常说明与世代原因各有固定文本', () {
    expect(const SyncNetworkDisabled().toString(), contains('同意'));
    expect(const SyncDatabaseReplaced().toString(), contains('本机数据库'));
    expect(const SyncIdentityChanged().toString(), contains('账号或服务实例'));
    expect(
      const SyncSchemaMismatch(server: 3, client: 2).toString(),
      contains('v3'),
    );
    expect(
      const SyncSchemaMismatch(
        server: 43,
        client: 43,
        reason: '服务端要求数据库版本至少为 v44，请升级应用',
      ).toString(),
      '服务端要求数据库版本至少为 v44，请升级应用',
    );
    const device = SyncRosterDevice(
      deviceId: 'device-1',
      alias: '  书房电脑 ',
      syncedSeq: 12,
    );
    expect(device.trimmedAlias, '书房电脑');
    expect(
      SyncRosterDevice.fromServer(
        const ServerDevice(deviceId: 'device-2', alias: ' 自习室 '),
      ).trimmedAlias,
      '自习室',
    );
  });

  test('服务端协议版本与本机不同时，同步与重建都在发数据之前停下', () async {
    final old = FakeServer(protocolVersion: 99);
    final oldAccount = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: syncPreferences,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: old.client),
    );
    addTearDown(oldAccount.dispose);
    await oldAccount.setServerBaseUrl('http://server.test');
    await oldAccount.register(
      identifier: 'old-protocol@example.com',
      password: password,
      code: '123456',
    );
    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final sync = SyncService(
      account: oldAccount,
      database: rig.db,
      assets: rig.assets,
      cache: rig.cache,
      clock: clock,
      recordFailure: (error, stack, {required String kind}) {},
    );
    addTearDown(sync.close);

    await expectLater(
      sync.syncNow(),
      throwsA(
        isA<SyncSchemaMismatch>()
            .having((error) => error.server, 'server', 99)
            .having(
              (error) => error.client,
              'client',
              zhixinSyncProtocolVersion,
            ),
      ),
    );
    await expectLater(
      sync.prepareRebaseline(),
      throwsA(isA<SyncSchemaMismatch>()),
    );
    expect((await sync.status()).lastError, contains('v99'));
    expect(old.v2Rows, isEmpty, reason: '版本对不上时不推送任何记录');
  });

  test('推送途中云端世代变化时关掉自动同步并说明要重新核对', () async {
    await signIn();
    await account.setAutoSync(true);
    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: rig.cache,
      clock: clock,
      recordFailure: (error, stack, {required String kind}) {},
    );
    addTearDown(sync.close);
    await rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'local', 'name': '本机标签'}),
    );
    // 第一次推送之前另一台设备重建了云端：服务端按世代不符回 409。
    server.onPush = () async {
      server.v2Generations[server.userIdOf(email)] = 2;
    };

    await expectLater(
      sync.syncNow(confirmBaseline: true),
      throwsA(
        isA<SyncGenerationChanged>().having(
          (error) => error.cause,
          'cause',
          SyncGenerationCause.generationMismatch,
        ),
      ),
    );
    expect(await account.autoSync(), isFalse, reason: '世代不符时暂停自动同步');
    expect((await sync.status()).lastError, contains('世代已变化'));
  });

  test('拉取返回要求重建时按原因停下，并关掉自动同步', () async {
    final wrapped = FakeServer();
    final backend = wrapped.client;
    addTearDown(backend.close);
    final client = MockClient((request) async {
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      final response = await http.Response.fromStream(
        await backend.send(forwarded),
      );
      if (request.url.path != '/v2/sync/pull') return response;
      // 分页途中云端重建：这一页要求客户端重新对齐世代。
      final body = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
      body['reset_required'] = true;
      return http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    addTearDown(client.close);
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: syncPreferences,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'reset-required@example.com',
      password: password,
      code: '123456',
    );
    await account.setAutoSync(true);
    final rig = await openTestRig(clock: clock);
    addTearDown(rig.close);
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: rig.cache,
      clock: clock,
      recordFailure: (error, stack, {required String kind}) {},
    );
    addTearDown(sync.close);

    await expectLater(
      sync.syncNow(confirmBaseline: true),
      throwsA(
        isA<SyncGenerationChanged>().having(
          (error) => error.cause,
          'cause',
          SyncGenerationCause.resetRequired,
        ),
      ),
    );
    expect(await account.autoSync(), isFalse);
    expect((await sync.status()).lastError, contains('云端已重建'));
  });
}

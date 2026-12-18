import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart'
    show SyncGenerationChanged;
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/fake_server.dart';
import '../support/telemetry.dart';
import '../support/ui_harness.dart';

class _ResponseLostHttpClient extends http.BaseClient {
  _ResponseLostHttpClient(this._inner);

  final http.Client _inner;
  bool loseNextDeleteCloudResponse = false;
  bool rejectNextDeleteInvalidCredentials = false;
  int failNextDeleteCloudStatus = 0;
  final List<String> paths = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    paths.add('${request.method} ${request.url.path}');
    if (request.method == 'DELETE' && request.url.path == '/v1/cloud') {
      if (rejectNextDeleteInvalidCredentials) {
        rejectNextDeleteInvalidCredentials = false;
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              jsonEncode({'code': 'invalid_credentials', 'detail': 'bad'}),
            ),
          ),
          401,
          headers: const {'content-type': 'application/problem+json'},
        );
      }
      if (failNextDeleteCloudStatus != 0) {
        final code = failNextDeleteCloudStatus;
        failNextDeleteCloudStatus = 0;
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(jsonEncode({'code': 'unavailable', 'detail': 'err'})),
          ),
          code,
          headers: const {'content-type': 'application/problem+json'},
        );
      }
      final response = await _inner.send(request);
      if (loseNextDeleteCloudResponse) {
        loseNextDeleteCloudResponse = false;
        // 服务端已经执行清空，但模拟响应在半路丢失。
        await response.stream.drain<void>();
        throw const SocketException('模拟云端清空成功但响应丢失');
      }
      return response;
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

void main() {
  setUp(useFakeSecureStorage);

  Future<AppComposition> openSignedInComposition({
    required AppSpaces spaces,
    required String spaceId,
    required http.Client httpClient,
    required ValueNotifier<int> dataVersion,
  }) async {
    final comp = AppComposition(
      clock: systemClock,
      dataVersion: dataVersion,
      networkAllowedSource: () => true,
      spaces: spaces,
      spaceId: spaceId,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: httpClient),
    );
    await comp.initialize();
    return comp;
  }

  test('换代时备份取消保留待推，确认后隔离接收且不重放', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_clear_pause_');
    addTearDown(() => dir.delete(recursive: true));
    await disableTelemetryForTests(dir.path);

    final fake = FakeServer();
    final client = _ResponseLostHttpClient(fake.client);
    addTearDown(client.close);

    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    await DevicePreferencesStore(filesDir: dir.path)
        .setServerBaseUrl('http://server.test');
    final dv1 = ValueNotifier(0);
    addTearDown(dv1.dispose);

    final seedClient = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: fake.client,
    );
    addTearDown(seedClient.dispose);
    await seedClient.register(
      identifier: 'clear@example.com',
      password: 'password123',
      code: '123456',
      deviceName: 'seed',
    );

    final comp = await openSignedInComposition(
      spaces: spaces,
      spaceId: AppSpaces.local,
      httpClient: client,
      dataVersion: dv1,
    );
    addTearDown(comp.close);
    await comp.account.login(
      identifier: 'clear@example.com',
      password: 'password123',
    );

    await comp.account.setAutoSync(false);
    final sync = comp.sync!;
    final original = await comp.tasks.createGoal(title: '已同步');
    await sync.syncNow(confirmBaseline: true);
    final local = await comp.tasks.createGoal(title: '仅本机');
    final id = (await comp.account.snapshot()).session!.userId;
    fake.v2Generations[id] = 2;
    final confirmation = await sync.prepareRebaseline();
    final receive = sync.receiveCloud!;
    expect(await receive(confirmation, (_) async => false), isNull);
    expect(await sync.repo.pendingCount(), 1);
    fake.onPull = () async {
      throw const SocketException('中断');
    };
    await expectLater(
      receive(confirmation, (_) async => true),
      throwsA(isA<ServerProblem>()),
    );
    expect(await sync.repo.pendingCount(), 1);
    fake.onPull = null;
    await receive(
      confirmation,
      (packagePath) async => await File(packagePath).length() > 0,
    );
    expect(await sync.repo.cursor(), (generation: 2, lastSeq: 1));
    expect(await sync.repo.pendingCount(), 0);
    expect(await sync.repo.needsRebaseline(), isFalse);
    expect(await sync.repo.rowPayload('learning_goal', original), isNotNull);
    expect(await sync.repo.rowPayload('learning_goal', local), isNull);
    expect(client.paths.where((p) => p.endsWith('/push')), hasLength(1));
  });

  test('清空云端明确未执行时恢复自动同步；云端已清空但响应丢失或 5xx 时保持暂停且重启后不自动重传旧待推数据', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_clear_pause_');
    addTearDown(() => dir.delete(recursive: true));
    await disableTelemetryForTests(dir.path);

    final fake = FakeServer();
    final client = _ResponseLostHttpClient(fake.client);
    addTearDown(client.close);

    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    await DevicePreferencesStore(filesDir: dir.path)
        .setServerBaseUrl('http://server.test');
    final dv1 = ValueNotifier(0);
    addTearDown(dv1.dispose);

    final seedClient = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: fake.client,
    );
    addTearDown(seedClient.dispose);
    await seedClient.register(
      identifier: 'clear@example.com',
      password: 'password123',
      code: '123456',
      deviceName: 'seed',
    );

    final comp = await openSignedInComposition(
      spaces: spaces,
      spaceId: AppSpaces.local,
      httpClient: client,
      dataVersion: dv1,
    );
    addTearDown(comp.close);
    await comp.account.login(
      identifier: 'clear@example.com',
      password: 'password123',
    );
    await comp.account.setAutoSync(true);
    await comp.tasks.createGoal(title: '基线目标');
    await comp.sync!.syncNow(confirmBaseline: true);
    await comp.tasks.createGoal(title: '断网清空前的新本地待推');

    // 1. 明确未执行（密码错误）：清端失败后恢复 autoSync == true。
    client.rejectNextDeleteInvalidCredentials = true;
    await expectLater(
      comp.spaceCoordinator.clearAllData(password: 'wrong-pass'),
      throwsA(
        isA<ServerProblem>().having(
          (e) => e.code,
          'code',
          'invalid_credentials',
        ),
      ),
    );
    expect(await comp.account.autoSync(), isTrue);

    // 2. 模拟服务端清空已执行，但响应半路丢失：autoSync 必须继续暂停。
    final genBefore = fake.v2GenOf(
      (await comp.account.snapshot()).session!.userId,
    );
    client.loseNextDeleteCloudResponse = true;
    await expectLater(
      comp.spaceCoordinator.clearAllData(password: 'password123'),
      throwsA(isA<ServerProblem>().having((e) => e.code, 'code', 'offline')),
    );
    expect(
      fake.v2GenOf((await comp.account.snapshot()).session!.userId),
      genBefore + 1,
      reason: '云端实际上已经被清空并换代',
    );
    expect(await comp.account.autoSync(), isFalse);
    await comp.close();

    // 3. 重启应用后写入一条新记录：虽然已登录且已同意须知，autoSync 仍保持暂停，绝不触发自动推送。
    client.paths.clear();
    final dv2 = ValueNotifier(0);
    addTearDown(dv2.dispose);
    final restarted = await openSignedInComposition(
      spaces: spaces,
      spaceId: AppSpaces.local,
      httpClient: client,
      dataVersion: dv2,
    );
    addTearDown(restarted.close);
    expect(await restarted.account.autoSync(), isFalse);
    await restarted.tasks.createGoal(title: '重启后离线新增');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      client.paths.where((r) => r.contains('/v2/sync/push')),
      isEmpty,
      reason: '云端结果未知并重启后，旧待推数据不得自动重传覆盖已清空的云端',
    );

    // 4. 先核实云端状态（手动同步）会因世代变化拒绝推送，并继续保持暂停。
    await expectLater(
      restarted.sync!.syncNow(),
      throwsA(isA<SyncGenerationChanged>()),
    );
    expect(client.paths.where((r) => r.contains('/v2/sync/push')), isEmpty);
    expect(await restarted.account.autoSync(), isFalse);
  });

  test('清空云端返回 5xx 时同样保持 autoSync 暂停；无网络配置/未登录时恢复原偏好', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_clear_5xx_');
    addTearDown(() => dir.delete(recursive: true));
    await disableTelemetryForTests(dir.path);

    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    await DevicePreferencesStore(filesDir: dir.path)
        .setServerBaseUrl('http://server.test');

    final fake = FakeServer();
    final client = _ResponseLostHttpClient(fake.client);
    addTearDown(client.close);

    final dv = ValueNotifier(0);
    addTearDown(dv.dispose);
    final comp = await openSignedInComposition(
      spaces: spaces,
      spaceId: AppSpaces.local,
      httpClient: client,
      dataVersion: dv,
    );
    addTearDown(comp.close);

    final seedClient = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: fake.client,
    );
    addTearDown(seedClient.dispose);
    await seedClient.register(
      identifier: '5xx@example.com',
      password: 'password123',
      code: '123456',
      deviceName: 'seed',
    );
    await comp.account.login(
      identifier: '5xx@example.com',
      password: 'password123',
    );
    await comp.account.setAutoSync(true);

    client.failNextDeleteCloudStatus = 503;
    await expectLater(
      comp.spaceCoordinator.clearAllData(password: 'password123'),
      throwsA(isA<ServerProblem>().having((e) => e.status, 'status', 503)),
    );
    expect(await comp.account.autoSync(), isFalse);

    // 验证未登录（AccountSignedOut）属于明确未执行，会恢复 autoSync 偏好。
    await comp.account.logout(deleteSpace: false);
    await comp.account.setAutoSync(true);
    await expectLater(
      comp.spaceCoordinator.clearAllData(password: 'password123'),
      throwsA(isA<AccountSignedOut>()),
    );
    expect(await comp.account.autoSync(), isTrue);
  });
}

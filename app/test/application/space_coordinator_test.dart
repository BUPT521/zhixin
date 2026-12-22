import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/application/account_service.dart'
    show AccountConfigException, AccountSignedOut;
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/fake_server.dart';
import '../support/telemetry.dart';
import '../support/ui_harness.dart';

/// 空间协调器与装配之间的一层薄壳：空间读写转给装配，清空数据先暂停同步。
///
/// 有换空间入口的装配（登录后能切账号空间）与没有入口的装配走两条不同的清空
/// 路径，这里各用一个真实装配加假服务端核对。
void main() {
  setUp(useFakeSecureStorage);

  Future<({AppComposition composition, AppSpaces spaces, Directory dir})>
  openComposition({
    required String prefix,
    required bool Function() networkAllowed,
    Future<void> Function(
      String id, {
      required bool adoptLocal,
      required bool deleteCurrent,
      String? label,
    })?
    changeSpace,
    ServerClient Function(String baseUrl)? serverClientFactory,
  }) async {
    final dir = await Directory.systemTemp.createTemp(prefix);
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
      networkAllowedSource: networkAllowed,
      spaces: spaces,
      spaceId: AppSpaces.local,
      changeSpace: changeSpace,
      serverClientFactory: serverClientFactory,
    );
    addTearDown(composition.close);
    await composition.initialize();
    return (composition: composition, spaces: spaces, dir: dir);
  }

  test('空间协调器把空间操作转给装配，删除非当前空间不经过换空间', () async {
    final changes = <String>[];
    final opened = await openComposition(
      prefix: 'zhixin_space_coordinator_',
      networkAllowed: () => false,
      changeSpace:
          (
            id, {
            required bool adoptLocal,
            required bool deleteCurrent,
            String? label,
          }) async {
            changes.add('$id|$adoptLocal|$deleteCurrent|$label');
          },
    );
    final composition = opened.composition;
    final coordinator = composition.spaceCoordinator;

    expect(coordinator.managesSpaces, isTrue);
    expect(coordinator.spaceId, AppSpaces.local);
    expect(identical(coordinator.spaces, opened.spaces), isTrue);
    expect(coordinator.devicePaths.filesDir, opened.dir.path);
    expect(coordinator.closing, isFalse);

    // 装配上对外露出的几项在初始化之后已经就位。
    expect(await composition.serverBaseUrl(), defaultServerBaseUrl);
    expect(
      composition.devicePreferences.path,
      p.join(opened.dir.path, DevicePreferencesStore.fileName),
    );
    final packages = composition.dataPackages;
    expect(identical(composition.dataPackages, packages), isTrue);
    expect(identical(composition.runtime, composition.runtime), isTrue);

    // 设置页用到的两个应用级工厂都由装配给出：AI 服务取已配置的实例，
    // 保存模型配置前先经账号服务校验。
    expect(composition.services.settings.ai, isNotNull);
    await expectLater(
      composition.services.settings.edit.saveConfig(const LlmConfig()),
      throwsA(isA<AccountSignedOut>()),
    );

    // 已提交的本机业务行计数从零开始，写一条同步表行之后加一。
    expect(composition.localDataChanges, 0);
    await composition.tasks.createGoal(title: '协调器目标');
    expect(composition.localDataChanges, 1);

    // 非当前空间：直接删目录，不走换空间。
    final other = List.filled(32, 'a').join();
    await opened.spaces.open(other);
    expect(
      await Directory(opened.spaces.pathsFor(other).filesDir).exists(),
      isTrue,
    );
    await coordinator.deleteLocalSpace(other);
    expect(
      await Directory(opened.spaces.pathsFor(other).filesDir).exists(),
      isFalse,
    );
    expect(changes, isEmpty);

    // 当前空间：换成同一标识并删掉当前目录，交给装配处理。
    await coordinator.deleteLocalSpace(AppSpaces.local);
    expect(changes, ['${AppSpaces.local}|false|true|null']);

    await coordinator.changeSpace(other, adoptLocal: true, label: '账号空间');
    expect(changes.last, '$other|true|false|账号空间');

    await coordinator.closeSpace();
    expect(coordinator.closing, isTrue);
  });

  test('没有换空间入口时清空数据走整库重建并重置同步游标', () async {
    final fake = FakeServer();
    final seed = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: fake.client,
    );
    addTearDown(seed.dispose);

    final opened = await openComposition(
      prefix: 'zhixin_clear_local_only_',
      networkAllowed: () => true,
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: fake.client),
    );
    final composition = opened.composition;
    await DevicePreferencesStore(filesDir: opened.dir.path)
        .setServerBaseUrl('http://server.test');

    expect(composition.managesSpaces, isFalse);
    await seed.register(
      identifier: 'coordinate@example.com',
      password: 'password123',
      code: '123456',
      deviceName: 'seed',
    );
    await composition.account.login(
      identifier: 'coordinate@example.com',
      password: 'password123',
    );
    await composition.account.setAutoSync(true);
    await composition.tasks.createGoal(title: '清空前目标');
    await composition.sync!.syncNow(confirmBaseline: true);
    expect(
      await composition.sync!.repo.cursor(),
      isNot((generation: 0, lastSeq: 0)),
      reason: '清空前应已有一份同步位置',
    );

    await composition.spaceCoordinator.clearAllData(password: 'password123');

    // 整库重建：业务行清空、游标归零、自动同步保持暂停，空间目录仍在。
    expect(await composition.tasks.goals(), isEmpty);
    expect(await composition.sync!.repo.cursor(), (generation: 0, lastSeq: 0));
    expect(await composition.account.autoSync(), isFalse);
    expect(fake.cloudClearRequests, 1);
    expect(await Directory(opened.spaces.device.filesDir).exists(), isTrue);
    expect(
      await File(opened.spaces.pathsFor(AppSpaces.local).dbPath).exists(),
      isTrue,
    );
  });

  test('未同意联网时清空数据直接报配置问题，自动同步偏好恢复原值', () async {
    final fake = FakeServer();
    var allowed = true;
    final opened = await openComposition(
      prefix: 'zhixin_clear_offline_',
      networkAllowed: () => allowed,
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: fake.client),
    );
    final composition = opened.composition;
    await DevicePreferencesStore(filesDir: opened.dir.path)
        .setServerBaseUrl('http://server.test');
    final seed = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: fake.client,
    );
    addTearDown(seed.dispose);
    await seed.register(
      identifier: 'offline@example.com',
      password: 'password123',
      code: '123456',
      deviceName: 'seed',
    );
    await composition.account.login(
      identifier: 'offline@example.com',
      password: 'password123',
    );
    await composition.account.setAutoSync(true);

    // 登录之后用户撤回同意：清空云端的请求在发出去之前就被配置门拦住。
    allowed = false;
    await expectLater(
      composition.spaceCoordinator.clearAllData(password: 'password123'),
      throwsA(
        isA<AccountConfigException>().having(
          (error) => error.message,
          'message',
          contains('同意用户须知'),
        ),
      ),
    );
    expect(
      await composition.account.autoSync(),
      isTrue,
      reason: '请求没有发出时要把暂停前的自动同步偏好放回去',
    );
    expect(fake.cloudClearRequests, 0);
  });

  test('初始化成功之后丢弃连接再关闭，只关同步门不再关库', () async {
    final opened = await openComposition(
      prefix: 'zhixin_discard_connection_',
      networkAllowed: () => false,
    );
    final composition = opened.composition;
    expect(composition.initialized, isTrue);

    // 恢复或清空流程会换连接：先丢弃当前连接，关闭时只剩门要关。
    await composition.discardConnection();
    expect(composition.initialized, isFalse);

    await composition.close();
    expect(composition.closing, isTrue);
    expect(composition.gate.closed, isTrue);
  });
}

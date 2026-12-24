// 设置页的读写：模型配置、拍照方式、导出文件名与本机数据清空。
//
// 模型配置只存用户可选的几项，地址与访问令牌在保存与连接测试之前由账号服务现补，
// 未登录时不落库也不发请求；拍照方式经设置项的写到读走一遍；导出文件名按当前
// 时间口径的自然日拼出；清空本机数据本身由应用根执行，未注入时不做任何事。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/ai/llm_failure.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/settings_service.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/app_database.dart' show zhixinDbFileName;
import 'package:zhixin/data/repository/settings_repository.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/service_runtime.dart';
import '../support/test_db.dart';

void main() {
  late MutableTestClock clock;
  late TestRig rig;
  late LlmConfigStore store;

  SettingsService build({
    AiChatService? ai,
    Future<LlmConfig> Function(LlmConfig config)? authorizeConfig,
    Future<void> Function()? onResetAllData,
  }) {
    final service = SettingsService(
      settings: SettingsRepository(rig.db),
      transactions: rig.transactions,
      llmStore: store,
      ai: ai ?? AiChatService(store: store),
      runtime: testRuntime(
        policy: () => TimePolicy(clock: clock.call),
        filesDir: () => rig.filesDir,
        live: rig.db.live,
      ),
      packages: DataPackageService(
        filesDir: rig.filesDir,
        dbPath: p.join(rig.filesDir, zhixinDbFileName),
        appVersion: 'test',
        schemaVersion: zhixinSchemaVersion,
        clock: clock.call,
      ),
      authorizeConfig: authorizeConfig,
      onResetAllData: onResetAllData,
    );
    if (ai == null) addTearDown(service.ai.dispose);
    return service;
  }

  setUp(() async {
    clock = MutableTestClock(DateTime.utc(2026, 12, 22, 9));
    rig = await openTestRig(clock: clock.call);
    store = LlmConfigStore(MemorySecretStore());
  });

  tearDown(() async {
    await rig.close();
  });

  test('模型配置保存之后读得回来，清掉之后回到未配置', () async {
    final service = build();
    final initial = await service.config();
    expect(initial.isSuccess, isTrue);
    expect(initial.valueOrNull, isNull, reason: '还没保存过时是已读取但未配置');

    await service.saveConfig(
      const LlmConfig(model: 'zhixin-chat', contextWindowTokens: 8192),
    );
    final saved = await service.config();
    expect(saved.valueOrNull!.model, 'zhixin-chat');
    expect(saved.valueOrNull!.contextWindowTokens, 8192);
    expect(saved.valueOrNull!.apiKey, isEmpty);

    await service.clearConfig();
    final cleared = await service.config();
    expect(cleared.isSuccess, isTrue);
    expect(cleared.valueOrNull, isNull);
  });

  test('未登录时保存与连接测试都直接拒绝，配置不落库', () async {
    final authorized = <String>[];
    Future<LlmConfig> reject(LlmConfig config) async {
      authorized.add(config.model);
      throw const AccountSignedOut();
    }

    final service = build(authorizeConfig: reject);
    await expectLater(
      service.saveConfig(const LlmConfig(model: 'zhixin-chat')),
      throwsA(isA<AccountSignedOut>()),
    );
    await expectLater(
      service.testConfig(const LlmConfig(model: 'zhixin-chat')),
      throwsA(isA<AccountSignedOut>()),
    );
    expect(authorized, ['zhixin-chat', 'zhixin-chat']);
    expect((await service.config()).valueOrNull, isNull);
  });

  test('保存只用用户选的几项，连接测试带着补好的地址与令牌发探测请求', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(
        jsonEncode({
          'object': 'response',
          'status': 'completed',
          'output': [
            {
              'type': 'message',
              'role': 'assistant',
              'content': [
                {'type': 'output_text', 'text': '不会用工具', 'annotations': []},
              ],
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    addTearDown(client.close);
    final ai = AiChatService(store: store, httpClient: client);
    addTearDown(ai.dispose);
    final service = build(
      ai: ai,
      authorizeConfig: (config) async => config.copyWith(
        endpoint: 'http://server.test/v1/llm/responses',
        apiKey: 'token-1',
      ),
    );

    await service.saveConfig(
      const LlmConfig(model: 'zhixin-chat', allowImages: false),
    );
    final saved = (await store.read()).valueOrNull!;
    expect(saved.model, 'zhixin-chat');
    expect(saved.allowImages, isFalse);
    expect(saved.apiKey, isEmpty, reason: '访问令牌不写进本机配置');
    expect(saved.endpoint, isEmpty, reason: '接口地址不写进本机配置');

    await expectLater(
      service.testConfig(const LlmConfig(model: 'zhixin-chat')),
      throwsA(
        isA<LlmException>().having(
          (error) => error.failure,
          'failure',
          LlmFailure.toolUnsupported,
        ),
      ),
      reason: '模型没有返回提交探测的工具调用时不当作连接成功',
    );
    final probe = requests.single;
    expect(probe.url.toString(), 'http://server.test/v1/llm/responses');
    expect(probe.headers['Authorization'], 'Bearer token-1');
    final body = jsonDecode(probe.body) as Map<String, Object?>;
    expect(body['model'], 'zhixin-chat');
    expect(
      (body['tools'] as List).map((tool) => (tool as Map)['name']),
      contains('submit_probe'),
    );
  });

  test('拍照方式默认关闭，写入之后从库里读到的就是新值', () async {
    final service = build();
    expect(await service.useSystemCamera(), isFalse);

    final enabled = await service.setUseSystemCamera(true);
    expect(enabled.changed, isTrue);
    expect(
      await SettingsRepository(rig.db)
          .metadata(SettingsService.systemCameraKey),
      '1',
    );
    expect(await service.useSystemCamera(), isTrue);

    final disabled = await service.setUseSystemCamera(false);
    expect(disabled.changed, isTrue);
    expect(
      await SettingsRepository(rig.db)
          .metadata(SettingsService.systemCameraKey),
      '0',
    );
    expect(await service.useSystemCamera(), isFalse);
  });

  test('回答进度通知默认开启，写入之后从库里读到的就是新值', () async {
    final service = build();
    expect(await service.progressNotification(), isTrue);

    final disabled = await service.setProgressNotification(false);
    expect(disabled.changed, isTrue);
    expect(
      await SettingsRepository(rig.db)
          .metadata(SettingsService.progressNotificationKey),
      '0',
    );
    expect(await service.progressNotification(), isFalse);

    final enabled = await service.setProgressNotification(true);
    expect(enabled.changed, isTrue);
    expect(
      await SettingsRepository(rig.db)
          .metadata(SettingsService.progressNotificationKey),
      '1',
    );
    expect(await service.progressNotification(), isTrue);
  });

  test('导出文件名取当前时间口径的自然日', () async {
    final service = build();
    expect(service.exportFileName(), 'zhixin-20261222.zhixin.zip');

    // 跨过午夜之后文件名跟着换日，不缓存第一次拼出的名字。
    clock.advance(const Duration(hours: 15));
    expect(service.exportFileName(), 'zhixin-20261223.zhixin.zip');
  });

  test('清空本机数据交给应用根回调，没有注入时不做任何事', () async {
    final silent = build();
    await silent.resetAllData();
    expect(await SettingsRepository(rig.db).metadata('reset_called'), isNull);

    var calls = 0;
    final service = build(onResetAllData: () async => calls++);
    await service.resetAllData();
    expect(calls, 1);
  });
}

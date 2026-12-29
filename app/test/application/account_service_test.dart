import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/db/app_database.dart' show zhixinDbFileName;
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/ai/llm_protocol.dart';
import 'package:zhixin/ai/llm_transport.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/application/service_runtime.dart';
import 'package:zhixin/application/settings_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/domain/models/account_models.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/data/repository/settings_repository.dart';
import 'package:zhixin/domain/models/quota_purchase.dart';
import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

/// 保存模型配置的用例用固定时刻：提交时间落在这里。
DateTime _fixedClock() => DateTime(2026, 11, 7, 20);

void main() {
  late FakeServer server;
  late Directory dir;
  late AccountService account;
  late DevicePreferencesStore devicePreferences;
  late SyncPreferencesStore preferences;

  setUp(() async {
    server = FakeServer();
    dir = await Directory.systemTemp.createTemp('zhixin_account_test');
    devicePreferences = DevicePreferencesStore(filesDir: dir.path);
    preferences = SyncPreferencesStore(filesDir: dir.path);
    account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    await account.setServerBaseUrl('http://server.test');
  });

  tearDown(() async {
    account.dispose();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('等待账号服务地址时撤回同意，不创建客户端', () async {
    var allowed = true;
    var created = false;
    final service = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      networkAllowed: () => allowed,
      clientFactory: (_) {
        created = true;
        throw StateError('unexpected client');
      },
    );
    addTearDown(service.dispose);
    final request = service.requestRegisterVerification('test@example.com');
    allowed = false;
    await expectLater(request, throwsA(isA<AccountConfigException>()));
    expect(created, isFalse);
  });

  test('知新 API Key 使用账号令牌，输错当前密码时不刷新会话', () async {
    final operations = <String>[];
    final backend = server.client;
    addTearDown(backend.close);
    var revoked = false;
    const fullKey = 'test-model-proxy-key';
    const path = '/v1/me/api-keys';
    late String accessToken;
    final client = MockClient((request) async {
      if (!request.url.path.startsWith(path)) {
        final forwarded = http.Request(request.method, request.url)
          ..headers.addAll(request.headers)
          ..bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await backend.send(forwarded));
      }
      expect(request.headers['authorization'], 'Bearer $accessToken');
      operations.add('${request.method} ${request.url.path}');
      switch (request.method) {
        case 'POST':
          final body = jsonDecode(request.body) as Map;
          expect(body['name'], '本机脚本');
          if (body['password'] != 'password123') {
            return http.Response('{"code":"invalid_credentials"}', 401);
          }
          return http.Response(jsonEncode({'key': fullKey}), 201);
        case 'GET':
          return http.Response(
            jsonEncode({
              'keys': [
                {
                  'id': 'key-1',
                  'name': '本机脚本',
                  'prefix': 'test-prefix',
                  'revoked': revoked,
                  'created_at': '2026-11-25T02:00:00Z',
                  'last_used_at': '2026-11-25T03:00:00Z',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        case 'DELETE':
          revoked = true;
          return http.Response('', 204);
        default:
          fail('意外的 API Key 请求 ${request.method}');
      }
    });
    addTearDown(client.close);
    final keysAccount = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    addTearDown(keysAccount.dispose);
    final signedIn = await keysAccount.register(
      identifier: 'keys@example.test',
      password: 'password123',
      code: '123456',
    );
    accessToken = signedIn.session!.accessToken;

    await expectLater(
      keysAccount.createApiKey(name: '本机脚本', password: 'incorrect'),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_credentials',
        ),
      ),
    );
    expect(server.refreshRequests, isEmpty);
    expect(
      await keysAccount.createApiKey(name: '本机脚本', password: 'password123'),
      fullKey,
    );
    final key = (await keysAccount.apiKeys()).single;
    expect(key.prefix, 'test-prefix');
    expect(key.lastUsedAt, DateTime.utc(2026, 11, 25, 3));
    expect(key.revoked, isFalse);
    await keysAccount.revokeApiKey(key.id);
    expect((await keysAccount.apiKeys()).single.revoked, isTrue);
    await keysAccount.revokeAllApiKeys();
    expect(operations, [
      'POST $path',
      'POST $path',
      'GET $path',
      'DELETE $path/key-1',
      'GET $path',
      'DELETE $path',
    ]);
  });

  test('没有填写地址时使用默认服务地址，并能检查就绪状态', () async {
    final defaultDir = Directory('${dir.path}/default');
    final defaultAccount = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: defaultDir.path),
      syncPreferences: SyncPreferencesStore(filesDir: defaultDir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    addTearDown(defaultAccount.dispose);

    final snapshot = await defaultAccount.snapshot();
    expect(snapshot.serverBaseUrl, defaultServerBaseUrl);
    expect(snapshot.usesDefaultServer, isTrue);
    expect(snapshot.serverLabel, startsWith('默认地址：'));

    final ready = await defaultAccount.checkServer();
    expect(ready.ready, isTrue);
    expect(ready.protocolVersion, zhixinSyncProtocolVersion);
    expect(ready.schemaVersion, zhixinSchemaVersion);

    await defaultAccount.register(
      identifier: 'default@example.com',
      password: 'password123',
      code: '123456',
    );
    expect((await defaultAccount.quota()).freePoints, 40);
    expect(
      (await defaultAccount.models()).map((model) => model.id),
      contains('zhixin-chat'),
    );
  });

  test('模型列表按用途区分，聊天与嵌入共用额度', () async {
    await account.register(
      identifier: 'kind@example.com',
      password: 'password123',
      code: '123456',
    );

    final models = await account.models();
    final chat = models.singleWhere((model) => model.id == 'zhixin-chat');
    expect(chat.isChat, isTrue);
    expect(chat.dimensions, isNull);
    final embedding = models.singleWhere(
      (model) => model.id == 'zhixin-embedding-v2',
    );
    expect(embedding.isEmbedding, isTrue);
    expect(embedding.dimensions, 4);

    server.embeddingUsedMicroYuan = 20000;
    final quota = await account.quota();
    expect(quota.freePoints, 40);
    expect(quota.embeddingUsedPoints, 2.0);
    expect(quota.usedPoints, 2);
    expect(quota.chatUsedPoints, 0);
  });

  test('模型缺少用途或用途未知时跳过', () {
    expect(ServerModelKind.fromValue(null), isNull);
    expect(ServerModelKind.fromValue('embedding'), ServerModelKind.embedding);
    expect(ServerModelKind.fromValue('rerank'), isNull);
  });

  test('知新服务的嵌入地址与令牌每次现取，未登录时报来源不可用', () async {
    await expectLater(
      account.embeddingEndpoint(),
      throwsA(isA<EmbeddingSourceUnavailable>()),
    );

    final snapshot = await account.register(
      identifier: 'embed@example.com',
      password: 'password123',
      code: '123456',
    );
    final endpoint = await account.embeddingEndpoint();
    expect(endpoint.endpoint, 'http://server.test/v1/llm');
    expect(endpoint.apiKey, snapshot.session!.accessToken);

    final client = RemoteEmbeddingClient(
      spec: const EmbeddingModelSpec(
        id: 'zhixin-embedding-v2',
        dim: 4,
        provider: 'server',
      ),
      credentials: account.embeddingEndpoint,
      httpClient: server.client,
    );
    addTearDown(client.dispose);
    final vectors = await client.embedBatch([
      '熵',
      '导数是什么',
    ], purpose: EmbeddingPurpose.document);
    expect(vectors, hasLength(2));
    expect(server.embeddingTokens, [snapshot.session!.accessToken]);
    expect(server.embeddingPurposes, ['document']);

    server.embeddingQuotaExceeded = true;
    await expectLater(
      client.embed('熵', purpose: EmbeddingPurpose.query),
      throwsA(isA<EmbeddingSourceUnavailable>()),
    );

    await account.setServerBaseUrl('http://other-server.test');
    await expectLater(
      client.embed('熵', purpose: EmbeddingPurpose.query),
      throwsA(isA<EmbeddingSourceUnavailable>()),
    );
    expect(
      server.embeddingTokens,
      List.filled(2, snapshot.session!.accessToken),
    );
  });

  test('注册后保存会话，知新服务配置换成访问令牌', () async {
    final snapshot = await account.register(
      identifier: 'A@Example.com',
      password: 'password123',
      code: '123456',
    );
    expect(snapshot.signedIn, isTrue);
    expect(snapshot.displayLabel, 'a@example.com');
    expect(snapshot.serverBaseUrl, 'http://server.test');

    final authorized = await account.authorizeModelConfig(
      const LlmConfig(model: 'zhixin-chat'),
    );
    expect(authorized, isNotNull);
    expect(authorized!.apiKey, startsWith('access-'));
    expect(authorized.identityEpoch, account.identityEpoch);
    expect(LlmConfig.fromJson(authorized.toJson()).identityEpoch, isNull);
    expect(authorized.endpoint, 'http://server.test/v1/llm/responses');
    expect(authorized.model, 'zhixin-chat');
  });

  test('未登录时模型配置补不上地址与令牌，设置页据此要求先登录', () async {
    expect(
      await account.authorizeModelConfig(const LlmConfig(model: 'zhixin-chat')),
      isNull,
    );
    await expectLater(
      account.prepareModelConfig(const LlmConfig(model: 'zhixin-chat')),
      throwsA(isA<AccountSignedOut>()),
    );
  });

  test('保存只存模型名、上下文上限与图片开关，令牌与地址不进本机配置', () async {
    await account.register(
      identifier: 'save@example.com',
      password: 'password123',
      code: '123456',
    );
    final rig = await openTestRig(clock: _fixedClock);
    addTearDown(rig.close);
    final settings = SettingsRepository(rig.db);
    final store = LlmConfigStore(MemorySecretStore());
    final ai = AiChatService(
      store: store,
      configSource: () async =>
          account.authorizeModelConfig((await store.read()).valueOrNull),
    );
    addTearDown(ai.dispose);
    final service = SettingsService(
      settings: settings,
      transactions: rig.transactions,
      llmStore: store,
      ai: ai,
      runtime: ServiceRuntime(
        policySource: () => TimePolicy(clock: _fixedClock),
        filesDirSource: () => rig.filesDir,
      ),
      packages: DataPackageService(
        filesDir: rig.filesDir,
        dbPath: p.join(rig.filesDir, zhixinDbFileName),
        appVersion: 'test',
        schemaVersion: zhixinSchemaVersion,
      ),
      authorizeConfig: account.prepareModelConfig,
    );

    const form = LlmConfig(model: 'zhixin-chat', contextWindowTokens: 8192);
    await service.saveConfig(form);
    final saved = (await store.read()).valueOrNull!;
    expect(saved.model, 'zhixin-chat');
    expect(saved.contextWindowTokens, 8192);
    expect(saved.apiKey, isEmpty);
    expect(saved.endpoint, isEmpty);
    // 回答路径每次现取：地址按服务地址拼，令牌是当前访问令牌。
    final current = await ai.config();
    expect(
      current.valueOrNull!.endpoint,
      'http://server.test/v1/llm/responses',
    );
    expect(current.valueOrNull!.apiKey, startsWith('access-'));
  });

  test('访问令牌被服务端作废时自动刷新并重试一次', () async {
    await account.register(
      identifier: 'b@example.com',
      password: 'password123',
      code: '123456',
    );
    final before = await account.prepareModelConfig(const LlmConfig());
    server.expireAccess = true;
    final quota = await account.quota();
    expect(quota.freePoints, 40);
    final after = await account.prepareModelConfig(const LlmConfig());
    expect(after.apiKey, isNot(before.apiKey));
    expect(after.sameAuthorizationAs(before), isTrue);
    final snapshot = await account.snapshot();
    expect(snapshot.signedIn, isTrue);
  });

  test('刷新响应丢失时用同一个 request_id 重试旧刷新令牌', () async {
    await account.register(
      identifier: 'l@example.com',
      password: 'password123',
      code: '123456',
    );
    // 下一次带令牌的请求被判过期，客户端先刷新；刷新在服务端已经轮换成功，
    // 但响应在返回之前断开，客户端应当用同一个标识与旧刷新令牌再试一次。
    server.expireAccess = true;
    server.dropNextRefreshResponse = true;

    final quota = await account.quota();
    expect(quota.freePoints, 40);
    expect(server.refreshRequests, hasLength(2));
    final first = server.refreshRequests[0];
    final retry = server.refreshRequests[1];
    expect(first.refreshToken, retry.refreshToken);
    expect(first.requestId, isNotEmpty);
    expect(retry.requestId, first.requestId);
    expect((await account.snapshot()).signedIn, isTrue);
  });

  test('刷新响应丢失后重启，窗口内用同一 request_id 完成刷新', () async {
    final secrets = MemorySecretStore();
    final store = AccountStore(secrets);
    var clock = DateTime.now();
    final services = <AccountService>[];
    AccountService build() {
      final service = AccountService(
        store: store,
        devicePreferences: devicePreferences,
        syncPreferences: preferences,
        now: () => clock,
        clientFactory: (baseUrl) =>
            ServerClient(baseUrl: baseUrl, httpClient: server.client),
      );
      services.add(service);
      return service;
    }

    addTearDown(() {
      for (final service in services) {
        if (!service.disposed) service.dispose();
      }
    });

    final first = build();
    final signedIn = await first.register(
      identifier: 'restart@example.com',
      password: 'password123',
      code: '123456',
    );
    final oldAccessToken = signedIn.session!.accessToken;
    final oldRefreshToken = signedIn.session!.refreshToken;

    // 按注入时钟让访问令牌过期；这次刷新与它的重试都在响应返回前断开。
    clock = clock.add(const Duration(hours: 2));
    server.dropRefreshResponses = 2;
    await expectLater(
      first.quota(),
      throwsA(
        isA<ServerProblem>().having((error) => error.code, 'code', 'offline'),
      ),
    );
    final pending = await store.read();
    expect(pending, isNotNull);
    expect(pending!.refreshRequestId, isNotNull);
    expect(pending.refreshStartedAt, isNotNull);
    expect(server.refreshRequests, hasLength(2));
    final requestId = server.refreshRequests.first.requestId;
    expect(
      server.refreshRequests.every((entry) => entry.requestId == requestId),
      isTrue,
    );

    // 进程重启：新实例读同一份会话；还在安全窗口内，因此沿用同一个标识与旧
    // 刷新令牌，服务端按同一次刷新返回原来的响应。
    first.dispose();
    clock = clock.add(const Duration(seconds: 10));
    final restarted = build();
    final quota = await restarted.quota();
    expect(quota.freePoints, 40);
    expect(server.refreshRequests, hasLength(3));
    final resumed = server.refreshRequests.last;
    expect(resumed.requestId, requestId);
    expect(resumed.refreshToken, oldRefreshToken);

    final saved = await store.read();
    expect(saved, isNotNull);
    expect(saved!.refreshRequestId, isNull);
    expect(saved.refreshStartedAt, isNull);
    expect(saved.accessToken, isNot(oldAccessToken));
  });

  test('刷新标识超出客户端安全窗口时不再发送旧刷新令牌', () async {
    final secrets = MemorySecretStore();
    final store = AccountStore(secrets);
    var clock = DateTime.now();
    final services = <AccountService>[];
    AccountService build() {
      final service = AccountService(
        store: store,
        devicePreferences: devicePreferences,
        syncPreferences: preferences,
        now: () => clock,
        clientFactory: (baseUrl) =>
            ServerClient(baseUrl: baseUrl, httpClient: server.client),
      );
      services.add(service);
      return service;
    }

    addTearDown(() {
      for (final service in services) {
        if (!service.disposed) service.dispose();
      }
    });

    final first = build();
    await first.register(
      identifier: 'window@example.com',
      password: 'password123',
      code: '123456',
    );
    clock = clock.add(const Duration(hours: 2));
    server.dropRefreshResponses = 2;
    await expectLater(
      first.quota(),
      throwsA(
        isA<ServerProblem>().having((error) => error.code, 'code', 'offline'),
      ),
    );
    expect(server.refreshRequests, hasLength(2));
    expect((await store.read())!.refreshRequestId, isNotNull);

    // 超过客户端安全窗口（45 秒），但服务端的同次重试宽限还没结束；客户端自己
    // 不再发送旧刷新令牌，直接清掉会话要求重新登录。
    first.dispose();
    clock = clock.add(const Duration(seconds: 50));
    final restarted = build();
    await expectLater(restarted.quota(), throwsA(isA<AccountSignedOut>()));
    expect(server.refreshRequests, hasLength(2));
    expect(await store.read(), isNull);
    expect(await secrets.read(AccountStore.sessionKey), isNull);
    expect((await restarted.snapshot()).signedIn, isFalse);
  });

  test('同一身份的并发调用只发起一次逻辑刷新', () async {
    final secrets = MemorySecretStore();
    final store = _StaleReadAccountStore(secrets);
    var clock = DateTime.now();
    final service = AccountService(
      store: store,
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      now: () => clock,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    addTearDown(service.dispose);
    final signedIn = await service.register(
      identifier: 'single-flight@example.com',
      password: 'password123',
      code: '123456',
    );
    final oldAccessToken = signedIn.session!.accessToken;
    clock = clock.add(const Duration(hours: 2));

    final gate = Completer<void>();
    server.delayRefresh = gate.future;
    final quotaCall = service.quota();
    final modelsCall = service.models();
    while (server.refreshRequests.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    // 让第二个调用走到等待刷新任务的位置；旧实现会在这里再读一次会话并另起
    // 一次刷新。
    await Future<void>.delayed(const Duration(milliseconds: 20));
    gate.complete();
    await _waitUntilSessionRotated(secrets, oldAccessToken);
    store.staleReadRelease.complete();

    expect((await quotaCall).freePoints, 40);
    expect(
      (await modelsCall).map((model) => model.id),
      contains('zhixin-chat'),
    );
    expect(server.refreshRequests, hasLength(1));
    // 从读会话开始共享：两次调用各读一次，刷新任务读一次，没有第四次读数。
    expect(store.sessionReads, 3);
  });

  test('旧刷新写入阻塞期间登录新账号，最终只保留新会话', () async {
    final secrets = _BlockedSessionStore();
    final store = AccountStore(secrets);
    var clock = DateTime.now();
    final service = AccountService(
      store: store,
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      now: () => clock,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    addTearDown(service.dispose);
    Future<AccountSnapshot> register(String id) => service.register(
      identifier: '$id@example.com',
      password: 'password123',
      code: '123456',
    );
    await register('first');
    final epoch = service.identityEpoch;
    clock = clock.add(const Duration(hours: 2));
    secrets.blockNext = true;
    final refresh = expectLater(
      service.quota(),
      throwsA(isA<AccountSignedOut>()),
    );
    await secrets.blocked.future;
    final login = register('second');
    try {
      for (var i = 0; i < 200 && service.identityEpoch == epoch; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(service.identityEpoch, greaterThan(epoch));
      expect(secrets.overlap, isFalse);
    } finally {
      secrets.release.complete();
    }
    await refresh;
    final signedIn = await login;
    expect((await store.read())?.accessToken, signedIn.session!.accessToken);
  });

  test('换账号与退出登录清除本次刷新标识', () async {
    final secrets = MemorySecretStore();
    final store = AccountStore(secrets);
    var clock = DateTime.now();
    final service = AccountService(
      store: store,
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      now: () => clock,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    addTearDown(service.dispose);
    final first = await service.register(
      identifier: 'switch-a@example.com',
      password: 'password123',
      code: '123456',
    );
    clock = clock.add(const Duration(hours: 2));
    server.dropRefreshResponses = 2;
    await expectLater(
      service.quota(),
      throwsA(
        isA<ServerProblem>().having((error) => error.code, 'code', 'offline'),
      ),
    );
    final pending = (await store.read())!;
    final abandonedRequestId = pending.refreshRequestId;
    expect(abandonedRequestId, isNotNull);
    expect(pending.refreshStartedAt, isNotNull);

    // 退出登录连同本次刷新的标识一起清掉。
    await service.logout();
    expect(await store.read(), isNull);

    // 换一个账号：新会话不带旧账号留下的刷新标识。
    final second = await service.register(
      identifier: 'switch-b@example.com',
      password: 'password123',
      code: '123456',
    );
    expect(second.session!.userId, isNot(first.session!.userId));
    final adopted = (await store.read())!;
    expect(adopted.refreshRequestId, isNull);
    expect(adopted.refreshStartedAt, isNull);

    // 新账号第一次刷新自己生成标识，不复用旧账号留下的那个。
    clock = clock.add(const Duration(hours: 2));
    await service.quota();
    expect(server.refreshRequests.last.requestId, isNot(abandonedRequestId));
  });

  test('会话过期判断使用注入时钟', () async {
    final secrets = MemorySecretStore();
    final store = AccountStore(secrets);
    await store.save(
      AccountSession(
        userId: 'user-clock',
        serverOrigin: 'http://server.test',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
        accessExpiresAt: DateTime.now().add(const Duration(minutes: 30)),
        refreshExpiresAt: DateTime.now().add(const Duration(days: 30)),
      ),
    );
    final service = AccountService(
      store: store,
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      now: () => DateTime.now().add(const Duration(days: 40)),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    addTearDown(service.dispose);

    // 真实时钟还没到过期时间，注入时钟已经在 40 天之后：按会话过期处理，
    // 不再发出请求。
    await expectLater(service.quota(), throwsA(isA<AccountSignedOut>()));
    expect(server.refreshRequests, isEmpty);
    expect(await store.read(), isNull);
    expect((await service.snapshot()).signedIn, isFalse);
  });

  test('登录时密码错误返回 invalid_credentials', () async {
    await account.register(
      identifier: 'c@example.com',
      password: 'password123',
      code: '123456',
    );
    await account.logout();
    await expectLater(
      account.login(identifier: 'c@example.com', password: 'wrong-password'),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_credentials',
        ),
      ),
    );
  });

  test('验证码登录换到会话，验证码用过之后不能再用', () async {
    await account.register(
      identifier: 'g@example.com',
      password: 'password123',
      code: '123456',
    );
    await account.logout();
    await account.requestLoginVerification('g@example.com');
    final code = server.codeFor('g@example.com', 'login')!;
    final signedIn = await account.loginWithCode(
      identifier: 'g@example.com',
      code: code,
    );
    expect(signedIn.signedIn, isTrue);
    expect(signedIn.profile?.identities.single.verified, isTrue);

    await account.logout();
    await expectLater(
      account.loginWithCode(identifier: 'g@example.com', code: code),
      throwsA(
        isA<ServerProblem>().having(
          (error) => error.code,
          'code',
          'invalid_code',
        ),
      ),
    );
    await account.requestLoginVerification('nobody@example.com');
  });

  test('登录读取空间偏好期间服务关闭，迟到的登录不能再切换空间', () async {
    final prefs = _BlockedAutoSyncStore(filesDir: dir.path);
    var switched = false;
    final service = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: prefs,
      onSignedIn: (_, _, {required restoring}) async {
        switched = true;
      },
      clientFactory: (url) =>
          ServerClient(baseUrl: url, httpClient: server.client),
    );
    final login = service.register(
      identifier: 'closing@example.com',
      password: 'password123',
      code: '123456',
    );
    await prefs.blocked.future;
    service.dispose();
    prefs.release.complete(false);
    await expectLater(login, throwsA(isA<AccountSignedOut>()));
    expect(switched, isFalse);
  });

  test('清除会话时关闭旧空间，迟到的退出不能删除当前空间', () async {
    final store = _BlockedClearStore();
    final signedOut = <bool>[];
    final service = AccountService(
      store: store,
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      onSignedOut: (deleteSpace) async => signedOut.add(deleteSpace),
      clientFactory: (url) =>
          ServerClient(baseUrl: url, httpClient: server.client),
    );
    await service.register(
      identifier: 'closing@example.com',
      password: 'password123',
      code: '123456',
    );
    final logout = service.logout(deleteSpace: true);
    await store.blocked.future;
    service.dispose();
    store.release.complete();
    await logout;
    expect(await store.read(), isNull);
    expect(signedOut, isEmpty);
  });

  test('退出登录清掉本机会话，云端数据保留', () async {
    final snapshot = await account.register(
      identifier: 'd@example.com',
      password: 'password123',
      code: '123456',
    );
    final userId = snapshot.session!.userId;
    await account.logout();
    expect((await account.snapshot()).signedIn, isFalse);
    expect(
      await account.authorizeModelConfig(const LlmConfig(model: 'zhixin-chat')),
      isNull,
    );
    expect(server.userIdOf('d@example.com'), userId);
  });

  test('没有空间切换入口时退出登录也清掉同步状态与待执行的重试', () async {
    final timers = <Timer>[];
    Timer timerFactory(Duration delay, void Function() callback) {
      final timer = Timer(delay, callback);
      timers.add(timer);
      return timer;
    }

    final rig = await openTestRig();
    addTearDown(rig.close);
    // 单空间模式（没有空间切换入口）下，账号服务只通过这条回调通知同步服务。
    late final SyncService sync;
    final service = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
      onSyncStateCleared: () => sync.releaseSyncCursor(),
    );
    addTearDown(service.dispose);
    sync = SyncService(
      account: service,
      database: rig.db,
      assets: rig.assets,
      cache: rig.cache,
      clock: systemClock,
      recordFailure: (error, stack, {required String kind}) {},
      timerFactory: timerFactory,
    );
    addTearDown(sync.close);
    await service.setServerBaseUrl('http://server.test');
    final snapshot = await service.register(
      identifier: 'h@example.com',
      password: 'password123',
      code: '123456',
    );
    final userId = snapshot.session!.userId;
    await preferences.saveSyncState(
      SyncState(userId: userId, serverOrigin: 'http://server.test'),
    );
    server.putDevice(userId, deviceId: 'other-device', alias: '另一台');
    await service.setAutoSync(true);
    await sync.refreshDevices();
    expect(sync.devices, isNotEmpty, reason: '退登之前名册已经读到');
    await sync.schedule();
    expect(timers, hasLength(1), reason: '排期会留下一个待执行的重试');
    expect(timers.single.isActive, isTrue);

    await service.logout();

    expect(await preferences.syncState(), isNull, reason: '偏好文件里的同步状态清掉');
    expect(sync.devices, isEmpty, reason: '内存里的设备名册清掉');
    expect(timers.single.isActive, isFalse, reason: '待执行的重试定时器取消');
  });

  test('清除云端数据一次清空备份、同步行与附件，账号还在', () async {
    final snapshot = await account.register(
      identifier: 'e@example.com',
      password: 'password123',
      code: '123456',
    );
    final userId = snapshot.session!.userId;
    server.putSyncedTag(userId);
    server.backups[userId] = [
      FakeBackup(
        meta: {'id': 'backup-1', 'sha256': '', 'size': 0},
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    ];
    server.blobs[userId] = {
      'a' * 64: Uint8List.fromList([4, 5, 6]),
    };
    await account.clearCloudData(password: 'password1');
    expect(server.cloudClearRequests, 1);
    expect(server.v2Rows[userId], isNull);
    expect(server.v2HeadOf(userId), 0);
    expect(server.v2GenOf(userId), 2);
    expect(server.backups[userId], isNull);
    expect(server.blobs[userId], isNull);
    expect((await account.snapshot()).signedIn, isTrue);
    expect(server.userIdOf('e@example.com'), userId);
  });

  test('清除期间服务端返回 409 时不算失败，游标保留并可重试', () async {
    final snapshot = await account.register(
      identifier: 'e2@example.com',
      password: 'password123',
      code: '123456',
    );
    final userId = snapshot.session!.userId;
    await preferences.saveSyncState(
      SyncState(userId: userId, serverOrigin: 'http://server.test'),
    );
    server.cloudClearConflicts = 1;

    await expectLater(
      account.clearCloudData(password: 'password1'),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.isConflict, 'conflict', true)
            .having((error) => error.status, 'status', 409),
      ),
    );
    // 上一次清除还没结束时不清游标，用户稍后重试即可。
    expect(await preferences.syncState(), isNotNull);
    expect(server.cloudClearRequests, 1);

    await account.clearCloudData(password: 'password1');
    expect(server.cloudClearRequests, 2);
    expect(await preferences.syncState(), isNull);
  });

  test('注册验证码确认邮箱后直接显示已验证的登录方式', () async {
    final snapshot = await account.register(
      identifier: 'g@example.com',
      password: 'password123',
      code: '123456',
    );
    expect(snapshot.contactVerified, isTrue);
    // 登录之后立刻读到了资料，账号页因此能直接列出登录方式。
    expect(snapshot.displayLabel, 'g@example.com');
  });
  test('忘记密码重设之后清掉本机会话，旧密码与旧令牌失效', () async {
    await account.register(
      identifier: 'i@example.com',
      password: 'password123',
      code: '123456',
    );
    // 注册时验证过的邮箱已经是已确认状态，重设密码因此可以直接收到验证码。
    final oldSession = await account.snapshot();
    await account.logout();
    await account.requestPasswordReset('i@example.com');
    final resetCode = server.codeFor('i@example.com', 'reset_password')!;
    await account.resetPassword(
      identifier: 'i@example.com',
      code: resetCode,
      newPassword: 'newpassword123',
    );
    expect((await account.snapshot()).signedIn, isFalse);
    expect(oldSession.session, isNotNull);

    await expectLater(
      account.login(identifier: 'i@example.com', password: 'password123'),
      throwsA(isA<ServerProblem>()),
    );
    final again = await account.login(
      identifier: 'i@example.com',
      password: 'newpassword123',
    );
    expect(again.signedIn, isTrue);
  });

  test('删除账号清掉服务端数据与本机会话', () async {
    final snapshot = await account.register(
      identifier: 'f@example.com',
      password: 'password123',
      code: '123456',
    );
    final userId = snapshot.session!.userId;
    server.putSyncedTag(userId);
    await account.deleteAccount(password: 'password123');
    expect((await account.snapshot()).signedIn, isFalse);
    expect(server.v2Rows.containsKey(userId), isFalse);
  });

  test('删除账号时密码错误只提示密码错误，登录状态与账号保留', () async {
    final snapshot = await account.register(
      identifier: 'j@example.com',
      password: 'password123',
      code: '123456',
    );
    final userId = snapshot.session!.userId;

    await expectLater(
      account.deleteAccount(password: 'wrong-password'),
      throwsA(
        isA<ServerProblem>()
            .having((error) => error.code, 'code', 'invalid_credentials')
            .having((error) => error.userMessage, 'message', '邮箱或密码不正确'),
      ),
    );
    // 密码错误不刷新令牌再试，避免叠一次失败预算。
    expect(server.deleteAttempts, 1);
    expect((await account.snapshot()).signedIn, isTrue);
    expect((await account.snapshot()).session!.userId, userId);
    expect(server.userIdOf('j@example.com'), userId);

    await account.deleteAccount(password: 'password123');
    expect((await account.snapshot()).signedIn, isFalse);
  });

  test('会话按实例来源保存，别的实例读不到旧令牌', () async {
    final secrets = MemorySecretStore();
    final store = AccountStore(secrets);
    final now = DateTime.now();
    await store.save(
      AccountSession(
        userId: 'user-1',
        serverOrigin: 'https://a.test',
        accessToken: 'access-token',
        refreshToken: 'refresh-token',
        accessExpiresAt: now.add(const Duration(hours: 1)),
        refreshExpiresAt: now.add(const Duration(days: 30)),
      ),
    );
    expect(await store.read(origin: 'https://a.test'), isNotNull);
    expect(await store.read(origin: 'https://b.test'), isNull);
    expect((await store.read())!.serverOrigin, 'https://a.test');
  });

  test('刷新保留资料，退出登录时与会话一起清掉', () async {
    var snapshot = await account.register(
      identifier: 'profile@example.com',
      password: 'password123',
      code: '123456',
    );
    final session = snapshot.session!;
    final origin = session.serverOrigin;
    expect(
      snapshot.profile!.identities.single.identifier,
      'profile@example.com',
    );
    expect(await account.store.readProfile(origin: origin), isNotNull);

    // 令牌刷新只改会话，不动资料。
    await account.store.save(
      session.copyWith(
        accessToken: 'access-token-2',
        refreshToken: 'refresh-token-2',
        accessExpiresAt: DateTime.now().add(const Duration(hours: 1)),
        refreshExpiresAt: DateTime.now().add(const Duration(days: 30)),
      ),
    );
    expect(await account.store.readProfile(origin: origin), isNotNull);

    await account.logout();
    snapshot = await account.snapshot();
    expect(snapshot.signedIn, isFalse);
    expect(snapshot.profile, isNull);
    expect(await account.store.readProfile(origin: origin), isNull);
  });

  test('切换服务实例后不复用旧会话，同步游标清掉并暂停自动同步', () async {
    final snapshot = await account.register(
      identifier: 'm@example.com',
      password: 'password123',
      code: '123456',
    );
    final userId = snapshot.session!.userId;
    await preferences.setAutoSync(true);
    await preferences.saveSyncState(
      SyncState(userId: userId, serverOrigin: 'http://server.test'),
    );

    await account.setServerBaseUrl('http://other.test');
    final after = await account.snapshot();
    expect(after.signedIn, isFalse);
    expect(after.autoSync, isFalse);
    expect(await preferences.syncState(), isNull);

    // 切回旧实例也不会把旧会话还回来，需要重新登录。
    await account.setServerBaseUrl('http://server.test');
    expect((await account.snapshot()).signedIn, isFalse);
  });

  test('切换实例时进行中的刷新结果被丢弃', () async {
    await account.register(
      identifier: 'n@example.com',
      password: 'password123',
      code: '123456',
    );
    server.expireAccess = true;
    final gate = Completer<void>();
    server.delayRefresh = gate.future;

    final pending = account.quota();
    while (server.refreshRequests.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    // 刷新还卡在途中时换到另一个实例：这次刷新属于旧实例，结果不能写回。
    await account.setServerBaseUrl('http://other.test');
    gate.complete();

    await expectLater(pending, throwsA(isA<AccountSignedOut>()));
    expect((await account.snapshot()).signedIn, isFalse);
  });

  test('登录途中切换实例时丢弃这次登录结果', () async {
    await account.register(
      identifier: 'q@example.com',
      password: 'password123',
      code: '123456',
    );
    await account.logout();
    final gate = Completer<void>();
    server.delayLogin = gate.future;

    final pending = account.login(
      identifier: 'q@example.com',
      password: 'password123',
    );
    while (server.loginRequests == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    await account.setServerBaseUrl('http://other.test');
    gate.complete();

    await expectLater(pending, throwsA(isA<AccountSignedOut>()));
    expect((await account.snapshot()).signedIn, isFalse);
  });

  test('登录另一个账号时暂停自动同步并清掉旧游标', () async {
    final first = await account.register(
      identifier: 'o@example.com',
      password: 'password123',
      code: '123456',
    );
    await preferences.setAutoSync(true);
    await preferences.saveSyncState(
      SyncState(
        userId: first.session!.userId,
        serverOrigin: 'http://server.test',
      ),
    );

    await account.logout();
    final second = await account.register(
      identifier: 'p@example.com',
      password: 'password123',
      code: '123456',
    );
    expect(second.session!.userId, isNot(first.session!.userId));
    expect(second.autoSync, isFalse);
    expect(await preferences.syncState(), isNull);
  });

  // 项目技术审查 API-01 的验收：登录后经过账号服务拼出的地址，再经过真实传输
  // 层，最终请求必须落在服务端注册的 /v1/llm/responses。以前的用例分别验证
  // 地址拼接与由测试注入的完整地址，两者之间错位过一次，所以这里只经过
  // authorizeModelConfig，不注入地址。
  group('对话请求的跨层契约', () {
    late List<http.Request> sent;
    late HttpLlmClient Function(LlmConfig config) transport;

    setUp(() {
      sent = [];
      transport = (config) => HttpLlmClient(
        config: config,
        httpClient: MockClient.streaming((request, body) async {
          sent.add(request as http.Request);
          final reply = jsonEncode({
            'id': 'resp_1',
            'object': 'response',
            'status': 'completed',
            'output': [
              {
                'type': 'message',
                'role': 'assistant',
                'content': [
                  {'type': 'output_text', 'text': '好的', 'annotations': []},
                ],
              },
            ],
          });
          return http.StreamedResponse(
            Stream.value(utf8.encode(reply)),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
    });

    Future<LlmConfig> signedInConfig() async {
      await account.register(
        identifier: 'contract@example.com',
        password: 'password123',
        code: '123456',
      );
      final config = await account.authorizeModelConfig(
        const LlmConfig(model: 'zhixin-chat'),
      );
      return config!;
    }

    test('地址是 /v1/llm/responses，方法是 POST，鉴权头是当前访问令牌', () async {
      final config = await signedInConfig();
      final client = transport(config);
      addTearDown(client.dispose);

      final reply = await client.complete(
        system: '你是搭子',
        messages: const [LlmMessage(role: 'user', content: '在吗')],
        tools: const [],
      );
      expect(reply.text, '好的');

      final request = sent.single;
      expect(request.url.path, '/v1/llm/responses');
      expect(request.url.toString(), 'http://server.test/v1/llm/responses');
      expect(request.method, 'POST');
      expect(request.headers['Authorization'], 'Bearer ${config.apiKey}');
      expect(config.apiKey, startsWith('access-'));
    });

    test('请求体带 store: false，不带 temperature 与 top_p', () async {
      final config = await signedInConfig();
      final client = transport(config);
      addTearDown(client.dispose);

      await client.complete(
        system: '你是搭子',
        messages: const [LlmMessage(role: 'user', content: '在吗')],
        tools: const [],
      );

      final body = jsonDecode(sent.single.body) as Map<String, Object?>;
      expect(body['store'], isFalse);
      expect(body.containsKey('temperature'), isFalse);
      expect(body.containsKey('top_p'), isFalse);
      expect(body['model'], 'zhixin-chat');
      // 服务端的输出上限是 16 到 32768，客户端不能发出范围之外的请求。
      final limit = body['max_output_tokens'] as int;
      expect(limit, inInclusiveRange(16, 32768));
    });

    test('嵌入走 /v1/llm/embeddings，与对话地址分开', () async {
      await signedInConfig();
      final target = await account.embeddingEndpoint();
      expect(target.endpoint, 'http://server.test/v1/llm');
      expect(endpointUri(target, '/embeddings').path, '/v1/llm/embeddings');
    });
  });

  test('购买链接带上同一次点击的幂等键，概览保留 balance_unavailable', () async {
    final backend = server.client;
    addTearDown(backend.close);
    final purchaseBodies = <String>[];
    final client = MockClient((request) async {
      if (request.url.path == '/v1/me/model-quota-purchases') {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({'balance_points': 0, 'balance_unavailable': true}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        purchaseBodies.add(request.body);
        return http.Response(
          jsonEncode({
            'out_request_no': 'out-1',
            'purchase_url': 'https://example.test/pay',
            'expires_at': '2026-11-25T12:00:00Z',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await backend.send(forwarded));
    });
    addTearDown(client.close);
    final purchaseAccount = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    addTearDown(purchaseAccount.dispose);
    await purchaseAccount.register(
      identifier: 'purchase@example.test',
      password: 'password123',
      code: '123456',
    );

    final overview = await purchaseAccount.quotaPurchases();
    expect(overview.balanceUnavailable, isTrue);
    expect(overview.balancePoints, 0);

    // 同一次点击的重试发同一个键，服务端据此复用同一张链接。
    await purchaseAccount.quotaPurchaseLink(
      skuId: 'sku-1',
      clientRequestNo: 'req-1',
    );
    await purchaseAccount.quotaPurchaseLink(
      skuId: 'sku-1',
      clientRequestNo: 'req-1',
    );
    expect(purchaseBodies, hasLength(2));
    for (final body in purchaseBodies) {
      final decoded = jsonDecode(body) as Map<String, Object?>;
      expect(decoded['sku_id'], 'sku-1');
      expect(decoded['client_request_no'], 'req-1');
    }
  });

  test('购买失败按种类翻译给界面，429 带出等待时长', () async {
    final backend = server.client;
    addTearDown(backend.close);
    final client = MockClient((request) async {
      if (request.url.path == '/v1/me/model-quota-purchases' &&
          request.method == 'POST') {
        return http.Response(
          '{"code":"rate_limited","detail":"too many"}',
          429,
          headers: {
            'content-type': 'application/problem+json',
            'retry-after': '12',
          },
        );
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await backend.send(forwarded));
    });
    addTearDown(client.close);
    final purchaseAccount = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: preferences,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    addTearDown(purchaseAccount.dispose);
    await purchaseAccount.register(
      identifier: 'purchase-fail@example.test',
      password: 'password123',
      code: '123456',
    );

    await expectLater(
      purchaseAccount.quotaPurchaseLink(
        skuId: 'sku-1',
        clientRequestNo: 'req-1',
      ),
      throwsA(
        isA<QuotaPurchaseFailure>()
            .having(
              (error) => error.kind,
              'kind',
              QuotaPurchaseFailureKind.rateLimited,
            )
            .having(
              (error) => error.retryAfter,
              'retryAfter',
              const Duration(seconds: 12),
            ),
      ),
    );
  });
}

/// 会话读取可控的账号存储：前三次读会话正常返回，第四次读会被挂起，释放时
/// 返回刷新之前的旧值，用来模拟第二次刷新在读完会话时已经错过了第一次的结果。
/// 旧实现从这里拿到旧令牌与已经清空的登记，会再发一次刷新；修复后从读会话开始
/// 共享同一个刷新任务，第四次读根本不会发生。
class _StaleReadAccountStore extends AccountStore {
  _StaleReadAccountStore(super.secrets);

  final Completer<void> staleReadRelease = Completer<void>();
  int sessionReads = 0;
  AccountSession? _firstRead;

  // 只统计请求取会话的次数，更新名册时为保留其他账号读取的内容不计入。
  @override
  Future<AccountSession?> read({String? origin}) async {
    if (++sessionReads <= 3) {
      final value = await super.read(origin: origin);
      _firstRead ??= value;
      return value;
    }
    await staleReadRelease.future;
    return _firstRead;
  }
}

/// 等刷新把新的访问令牌写回会话；超时说明刷新没有完成。
Future<void> _waitUntilSessionRotated(
  MemorySecretStore secrets,
  String oldAccessToken,
) async {
  for (var attempt = 0; attempt < 500; attempt++) {
    final raw = await secrets.read(AccountStore.sessionKey);
    if (raw == null || !raw.contains(oldAccessToken)) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('刷新结果没有写入会话');
}

class _BlockedAutoSyncStore extends SyncPreferencesStore {
  _BlockedAutoSyncStore({required super.filesDir});

  final blocked = Completer<void>();
  final release = Completer<bool>();

  @override
  Future<bool> autoSync() {
    blocked.complete();
    return release.future;
  }
}

class _BlockedClearStore extends AccountStore {
  _BlockedClearStore() : super(MemorySecretStore());

  final blocked = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> clear() async {
    blocked.complete();
    await release.future;
    await super.clear();
  }
}

class _BlockedSessionStore extends MemorySecretStore {
  final blocked = Completer<void>();
  final release = Completer<void>();
  bool blockNext = false;
  bool overlap = false;

  @override
  Future<void> write(String key, String value) async {
    if (key == AccountStore.sessionKey) {
      if (blockNext) {
        blockNext = false;
        blocked.complete();
        await release.future;
      } else if (blocked.isCompleted && !release.isCompleted) {
        overlap = true;
      }
    }
    await super.write(key, value);
  }
}

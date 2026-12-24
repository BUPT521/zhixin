// 账号服务的令牌与联网分支：令牌作废、刷新被拒、切换实例与购买余额。
//
// 访问令牌只是短期凭据：过期或被服务端作废时先刷新再重试一次；刷新令牌本身被拒
// 说明登录已经失效，清掉本机会话并要求重新登录。切换服务实例之前先用无凭据请求
// 核对就绪状态与协议版本，失败时保留原地址。购买相关的失败翻译成面板能分辨的
// 种类，管理 API Key 的说明则按原因分开写，页面不各自拼文案。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/models/quota_purchase.dart';
import 'package:zhixin/domain/models/server_models.dart';

import '../support/fake_server.dart';

void main() {
  const email = 'token@example.com';
  const password = 'password123';

  late Directory dir;
  late DevicePreferencesStore devicePreferences;
  late SyncPreferencesStore syncPreferences;
  late List<AccountService> services;

  AccountService build({
    FakeServer? server,
    http.Client? client,
    DateTime Function()? now,
    bool Function()? networkAllowed,
    void Function()? onSessionExpired,
    Future<void> Function(bool deleteSpace)? onSignedOut,
  }) {
    final target = server ?? FakeServer();
    final service = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: devicePreferences,
      syncPreferences: syncPreferences,
      now: now,
      networkAllowed: networkAllowed,
      onSessionExpired: onSessionExpired,
      onSignedOut: onSignedOut,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client ?? target.client),
    );
    services.add(service);
    return service;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_account_token');
    devicePreferences = DevicePreferencesStore(filesDir: dir.path);
    syncPreferences = SyncPreferencesStore(filesDir: dir.path);
    services = [];
  });

  tearDown(() async {
    for (final service in services) {
      if (!service.disposed) service.dispose();
    }
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('管理 API Key 的失败按原因给说明，签发时另有两种说法', () {
    final account = build();
    expect(
      account.apiKeyErrorMessage(const AccountSignedOut()),
      '请登录知新账号后管理 API Key',
    );
    expect(
      account.apiKeyErrorMessage(
        const ServerProblem(code: 'invalid_credentials', status: 401),
      ),
      '当前密码不正确，请重新输入',
    );
    expect(
      account.apiKeyErrorMessage(
        const ServerProblem(code: 'conflict', status: 409),
        issuing: true,
      ),
      '有效密钥已达上限，请先撤销一把再申请',
    );
    expect(
      account.apiKeyErrorMessage(
        const ServerProblem(code: 'offline', status: 0),
        issuing: true,
      ),
      '未收到签发结果，请刷新列表确认后再试',
    );
    expect(
      account.apiKeyErrorMessage(
        const ServerProblem(code: 'offline', status: 0),
      ),
      '无法连接服务端，请检查网络与服务地址',
      reason: '列表请求遇到断网时按一般网络说明',
    );
    expect(
      account.apiKeyErrorMessage(
        const ServerProblem(code: 'conflict', status: 409),
      ),
      '云端数据已经变化，请先同步再试',
    );
    expect(
      account.apiKeyErrorMessage(StateError('boom'), issuing: true),
      '未取得完整 API Key，请刷新列表确认后再试',
    );
    expect(
      account.apiKeyErrorMessage(StateError('boom')),
      '无法管理 API Key，请稍后重试',
    );
    expect(const AccountSignedOut().toString(), contains('还没有登录'));
  });

  test('没有登录或撤回网络同意时取不到令牌，也不能取嵌入地址', () async {
    final account = build();
    await account.setServerBaseUrl('http://server.test');
    expect(await account.accessTokenOrNull(), isNull);
    await expectLater(
      account.embeddingEndpoint(),
      throwsA(
        isA<EmbeddingSourceUnavailable>().having(
          (error) => error.message,
          'message',
          '当前登录不可用，暂时无法使用知新服务的嵌入',
        ),
      ),
    );

    final signedIn = await account.register(
      identifier: email,
      password: password,
      code: '123456',
    );
    expect(
      await account.accessTokenOrNull(),
      signedIn.session!.accessToken,
      reason: '取到的令牌与当前会话一致',
    );

    // 撤回用户须知同意之后，取令牌与嵌入地址都按不可用处理，不再发请求。
    var allowed = true;
    final revoked = build(networkAllowed: () => allowed);
    await revoked.setServerBaseUrl('http://server.test');
    await revoked.register(
      identifier: 'revoked@example.com',
      password: password,
      code: '123456',
    );
    allowed = false;
    expect(await revoked.accessTokenOrNull(), isNull);
    await expectLater(
      revoked.embeddingEndpoint(),
      throwsA(isA<EmbeddingSourceUnavailable>()),
    );
  });

  test('模型配置等待令牌刷新期间撤回联网同意，不交付新令牌，重新同意后复用会话', () async {
    final server = FakeServer();
    var clock = DateTime.now();
    var allowedAgain = false;
    final account = build(
      server: server,
      now: () => clock,
      // 假服务收到刷新请求时撤回同意，响应仍会正常返回。
      networkAllowed: () => server.refreshRequests.isEmpty || allowedAgain,
    );
    await account.setServerBaseUrl('http://server.test');
    final initial = await account.register(
      identifier: email,
      password: password,
      code: '123456',
    );
    clock = clock.add(const Duration(hours: 2));
    expect(await account.authorizeModelConfig(const LlmConfig()), isNull);
    expect(server.refreshRequests, hasLength(1));
    expect(account.networkAllowed, isFalse);

    // 假服务以真实时间签发令牌，恢复测试时钟再检查是否需要重复刷新。
    clock = DateTime.now();
    allowedAgain = true;
    final prepared = await account.prepareModelConfig(const LlmConfig());
    expect(prepared.apiKey, isNotEmpty);
    expect(prepared.apiKey, isNot(initial.session!.accessToken));
    expect(server.refreshRequests, hasLength(1));
  });

  test('刷新令牌被服务端拒绝时清掉本机会话，界面要求重新登录', () async {
    final server = FakeServer();
    final backend = server.client;
    addTearDown(backend.close);
    var refreshRequests = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/v1/auth/refresh') {
        refreshRequests++;
        return http.Response(
          jsonEncode({'code': 'unauthorized'}),
          401,
          headers: {'content-type': 'application/problem+json'},
        );
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await backend.send(forwarded));
    });
    addTearDown(client.close);

    var clock = DateTime.now();
    var expiredNotices = 0;
    final account = build(
      server: server,
      client: client,
      now: () => clock,
      onSessionExpired: () => expiredNotices++,
    );
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'revoked@example.com',
      password: password,
      code: '123456',
    );

    // 注入时钟推到两小时之后：访问令牌已过期，下一次请求先刷新。
    clock = clock.add(const Duration(hours: 2));
    await expectLater(account.quota(), throwsA(isA<AccountSignedOut>()));
    expect(refreshRequests, 1);
    expect(expiredNotices, 1, reason: '登录失效时通知界面清掉登录态');
    expect((await account.snapshot()).signedIn, isFalse);
    await expectLater(
      account.snapshot(),
      completion(isA<AccountSnapshot>()),
      reason: '会话已经清掉，反复读快照不再发请求',
    );
    expect(await account.accessTokenOrNull(), isNull);
  });

  test('删除账号时访问令牌已过期，刷新之后用新令牌重试一次', () async {
    final server = FakeServer();
    final account = build(server: server);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'delete-refresh@example.com',
      password: password,
      code: '123456',
    );

    server.expireAccess = true;
    await account.deleteAccount(password: password);
    expect(server.refreshRequests, hasLength(1), reason: '删除请求 401 之后先刷新');
    expect(server.deleteAttempts, 0, reason: '不是密码错误，不记一次失败');
    expect((await account.snapshot()).signedIn, isFalse);
  });

  test('切换服务地址前核对就绪状态，协议不同与版本不兼容都不保存', () async {
    final account = build();
    await expectLater(
      account.configureServerBaseUrl('http://other.test'),
      throwsA(
        isA<AccountConfigException>().having(
          (error) => error.message,
          'message',
          '请先开启开发者模式',
        ),
      ),
    );
    expect(
      await account.serverBaseUrl(),
      defaultServerBaseUrl,
      reason: '没开开发者模式时保留默认地址',
    );

    await account.setDeveloperMode(true);
    await expectLater(
      account.configureServerBaseUrl('http://other.test?trace=1'),
      throwsA(isA<FormatException>()),
    );

    final mismatch = build(server: FakeServer(protocolVersion: 99));
    await mismatch.setDeveloperMode(true);
    await expectLater(
      mismatch.configureServerBaseUrl('http://other.test'),
      throwsA(
        isA<AccountConfigException>().having(
          (error) => error.message,
          'message',
          contains('同步协议 99'),
        ),
      ),
    );
    expect(await mismatch.serverBaseUrl(), defaultServerBaseUrl);

    final oldSchema = build(server: FakeServer(schemaVersion: 100));
    await oldSchema.setDeveloperMode(true);
    await expectLater(
      oldSchema.configureServerBaseUrl('http://other.test'),
      throwsA(
        isA<AccountConfigException>().having(
          (error) => error.message,
          'message',
          contains('v100'),
        ),
      ),
    );

    final offline = build(
      client: MockClient((_) async {
        throw http.ClientException('连接被拒绝');
      }),
    );
    await offline.setDeveloperMode(true);
    await expectLater(
      offline.configureServerBaseUrl('http://other.test'),
      throwsA(
        isA<AccountConfigException>().having(
          (error) => error.message,
          'message',
          '无法连接服务端，请检查网络与服务地址',
        ),
      ),
    );

    final notReady = build(
      client: MockClient(
        (_) async => http.Response(
          '{"status":"starting","schema_version":43,"sync_protocol_version":2}',
          200,
        ),
      ),
    );
    await notReady.setDeveloperMode(true);
    await expectLater(
      notReady.configureServerBaseUrl('http://other.test'),
      throwsA(
        isA<AccountConfigException>().having(
          (error) => error.message,
          'message',
          '该地址没有可用的知新服务',
        ),
      ),
    );

    final switched = build();
    await switched.setDeveloperMode(true);
    await switched.configureServerBaseUrl('http://other.test');
    expect(await switched.serverBaseUrl(), 'http://other.test');
  });

  test('购买余额按失败种类翻译给面板，成功后给出剩余与总量', () async {
    final server = FakeServer();
    final backend = server.client;
    addTearDown(backend.close);
    http.Response Function()? answer;
    final client = MockClient((request) async {
      if (request.url.path == '/v1/me/model-quota-purchases/quota') {
        return answer!();
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await backend.send(forwarded));
    });
    addTearDown(client.close);

    final account = build(server: server, client: client);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'quota@example.com',
      password: password,
      code: '123456',
    );

    answer = () => http.Response(
      jsonEncode({'remaining': 10, 'total': 20, 'used': 10}),
      200,
      headers: {'content-type': 'application/json'},
    );
    final balance = await account.quotaBalance();
    expect(balance.remaining, 10);
    expect(balance.total, 20);
    expect(balance.used, 10);

    Future<QuotaPurchaseFailureKind> kindOf(int status, String code) async {
      answer = () => http.Response(
        jsonEncode({'code': code}),
        status,
        headers: {'content-type': 'application/problem+json'},
      );
      try {
        await account.quotaBalance();
        fail('应当按购买失败抛出');
      } on QuotaPurchaseFailure catch (error) {
        return error.kind;
      }
    }

    expect(await kindOf(409, 'conflict'), QuotaPurchaseFailureKind.conflict);
    expect(
      await kindOf(403, 'unauthorized'),
      QuotaPurchaseFailureKind.contactUnverified,
      reason: '没有确认登录方式时额度不开放',
    );
    expect(
      await kindOf(503, 'unavailable'),
      QuotaPurchaseFailureKind.unavailable,
    );
    expect(
      await kindOf(400, 'invalid_request'),
      QuotaPurchaseFailureKind.unknown,
    );
  });

  test('退出、删号与重设密码把“删掉本机空间”的决定交给应用根', () async {
    final signedOut = <bool>[];
    final server = FakeServer();
    final account = build(
      server: server,
      onSignedOut: (deleteSpace) async => signedOut.add(deleteSpace),
    );
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'signed-out@example.com',
      password: password,
      code: '123456',
    );

    // 重设密码：服务端作废全部会话，这里按“保留本机空间”通知应用根。
    await account.requestPasswordReset('signed-out@example.com');
    final code = server.codeFor('signed-out@example.com', 'reset_password')!;
    await account.resetPassword(
      identifier: 'signed-out@example.com',
      code: code,
      newPassword: 'new-password-1',
    );
    // 第一次换成另一个服务实例时已经通知过一次“保留本机空间”，这里再通知一次。
    expect(signedOut, [false, false]);
    expect((await account.snapshot()).signedIn, isFalse);

    await account.login(
      identifier: 'signed-out@example.com',
      password: 'new-password-1',
    );
    await account.logout(deleteSpace: true);
    expect(signedOut, [false, false, true], reason: '退出时是否删除本机空间由页面决定');

    await account.login(
      identifier: 'signed-out@example.com',
      password: 'new-password-1',
    );
    await account.deleteAccount(password: 'new-password-1');
    expect(signedOut, [false, false, true, true], reason: '删号之后对应的本机空间一并删除');
  });

  test('会话已经不可用时，读快照本身按未登录处理并清掉本机会话', () async {
    var clock = DateTime.now();
    var expiredNotices = 0;
    final account = build(
      now: () => clock,
      onSessionExpired: () => expiredNotices++,
    );
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'expired@example.com',
      password: password,
      code: '123456',
    );
    final signedIn = await account.snapshot();
    expect(signedIn.signedIn, isTrue);
    expect(signedIn.displayLabel, 'expired@example.com');
    expect(signedIn.contactVerified, isTrue);
    expect(signedIn.serverLabel, 'http://server.test');

    // 注入时钟推到刷新令牌也过期之后：读快照就要按未登录处理，不再发请求。
    clock = clock.add(const Duration(days: 40));
    final expired = await account.snapshot();
    expect(expired.signedIn, isFalse);
    expect(expired.profile, isNull);
    expect(expiredNotices, 1);
  });

  test('自动同步开关保存之后返回整份快照，副本只替换给出的字段', () async {
    final account = build();
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'auto-sync@example.com',
      password: password,
      code: '123456',
    );
    expect(
      (await account.snapshot()).autoSync,
      isFalse,
      reason: '换到另一个服务实例时会先暂停自动同步，等用户确认后再开',
    );

    final switched = await account.withAutoSync(true);
    expect(switched.autoSync, isTrue);
    expect(
      switched.displayLabel,
      'auto-sync@example.com',
      reason: '整份快照保留资料与登录方式，页面不需要自己拼一份',
    );
    expect(switched.session, isNotNull);
    expect(await account.autoSync(), isTrue);

    final copy = switched.copyWith(serverBaseUrl: 'http://other.test');
    expect(copy.serverBaseUrl, 'http://other.test');
    expect(copy.session!.userId, switched.session!.userId);
    expect(copy.profile!.displayLabel, switched.profile!.displayLabel);
    expect(copy.autoSync, isTrue);
    expect(const AccountConfigException('请先开启开发者模式').toString(), '请先开启开发者模式');
  });

  test('DNS 失败或轮换前限流时清除新建刷新标识，超过 45 秒仍可恢复会话', () async {
    for (final mode in ['dns', '429']) {
      final server = FakeServer();
      final backend = server.client;
      addTearDown(backend.close);
      var failRefresh = true;
      var refreshCalls = 0;
      final client = MockClient((request) async {
        if (request.url.path == '/v1/auth/refresh') {
          refreshCalls++;
          if (failRefresh) {
            if (mode == 'dns') {
              throw const SocketException('Failed host lookup: server.test');
            }
            return http.Response(
              jsonEncode({'code': 'rate_limited'}),
              429,
              headers: {'content-type': 'application/problem+json'},
            );
          }
        }
        final forwarded = http.Request(request.method, request.url)
          ..headers.addAll(request.headers)
          ..bodyBytes = request.bodyBytes;
        return http.Response.fromStream(await backend.send(forwarded));
      });
      addTearDown(client.close);

      var clock = DateTime.now();
      final store = AccountStore(MemorySecretStore());
      final service = AccountService(
        store: store,
        devicePreferences: devicePreferences,
        syncPreferences: syncPreferences,
        now: () => clock,
        clientFactory: (baseUrl) =>
            ServerClient(baseUrl: baseUrl, httpClient: client),
      );
      services.add(service);
      await service.setServerBaseUrl('http://server.test');
      await service.register(
        identifier: '$mode@example.com',
        password: password,
        code: '123456',
      );
      clock = clock.add(const Duration(hours: 2));
      await expectLater(service.quota(), throwsA(isA<ServerProblem>()));
      expect(refreshCalls, 1, reason: '$mode 不应立即重试');
      final pending = await store.read();
      expect(pending, isNotNull);
      expect(pending!.refreshRequestId, isNull, reason: '$mode 未轮换令牌，应清除挂起标识');

      // 超过 45 秒后恢复网络，仍能正常刷新，不应强退 30 天会话。
      failRefresh = false;
      clock = clock.add(const Duration(minutes: 2));
      expect((await service.quota()).freePoints, 40);
      expect((await service.snapshot()).signedIn, isTrue);
    }
  });

  test('刷新已收到响应头后断流，立即重试与下次刷新复用同一标识', () async {
    final backend = FakeServer().client;
    addTearDown(backend.close);
    final requestIds = <String>[];
    final client = MockClient.streaming((request, body) async {
      final bytes = await body.toBytes();
      if (request.url.path == '/v1/auth/refresh') {
        final payload = jsonDecode(utf8.decode(bytes)) as Map;
        requestIds.add(payload['request_id'] as String);
        if (requestIds.length <= 2) {
          return http.StreamedResponse(
            Stream<List<int>>.error(
              const SocketException('Socket is not connected'),
            ),
            200,
          );
        }
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = bytes;
      return backend.send(forwarded);
    });
    addTearDown(client.close);
    var clock = DateTime.now();
    final service = build(client: client, now: () => clock);
    await service.setServerBaseUrl('http://server.test');
    await service.register(
      identifier: email,
      password: password,
      code: '123456',
    );
    clock = clock.add(const Duration(hours: 2));
    await expectLater(service.quota(), throwsA(isA<ServerProblem>()));
    expect(requestIds, hasLength(2));
    expect((await service.store.read())!.refreshRequestId, requestIds.first);
    expect((await service.quota()).freePoints, 40);
    expect(requestIds, hasLength(3));
    expect(requestIds.toSet(), hasLength(1));
    expect((await service.store.read())!.refreshRequestId, isNull);
  });

  for (final status in [500, 502, 503, 504]) {
    test('令牌已轮换但客户端收到 $status，窗口内仍能按原标识恢复', () async {
      final server = FakeServer();
      final backend = server.client;
      addTearDown(backend.close);
      var loseResponse = true;
      final client = MockClient((request) async {
        final forwarded = http.Request(request.method, request.url)
          ..headers.addAll(request.headers)
          ..bodyBytes = request.bodyBytes;
        final response = await http.Response.fromStream(
          await backend.send(forwarded),
        );
        if (loseResponse && request.url.path == '/v1/auth/refresh') {
          expect(response.statusCode, 200);
          loseResponse = false;
          return http.Response('Upstream error', status);
        }
        return response;
      });
      addTearDown(client.close);
      var clock = DateTime.now();
      final service = build(client: client, now: () => clock);
      await service.setServerBaseUrl('http://server.test');
      await service.register(
        identifier: email,
        password: password,
        code: '123456',
      );
      clock = clock.add(const Duration(hours: 2));
      await expectLater(
        service.quota(),
        throwsA(isA<ServerProblem>().having((e) => e.status, 'status', status)),
      );
      final first = server.refreshRequests.single;
      expect(first.requestId, isNotEmpty);
      expect((await service.store.read())!.refreshRequestId, first.requestId);
      clock = clock.add(const Duration(seconds: 10));
      expect((await service.quota()).freePoints, 40);
      expect(server.refreshRequests, [first, first]);
      expect((await service.store.read())!.refreshRequestId, isNull);
    });
  }

  test('先出现不确定失败后，重试遇到 DNS 失败仍保留刷新标识', () async {
    var clock = DateTime.now();
    // 已有挂起标识时，即便重试遭遇 DNS 失败也不得清除。
    final dnsServer = FakeServer();
    final dnsBackend = dnsServer.client;
    addTearDown(dnsBackend.close);
    var dnsCalls = 0;
    final dnsClient = MockClient((request) async {
      if (request.url.path == '/v1/auth/refresh') {
        dnsCalls++;
        if (dnsCalls == 1) {
          throw http.ClientException('connection reset after send');
        }
        throw const SocketException('Failed host lookup: server.test');
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await dnsBackend.send(forwarded));
    });
    addTearDown(dnsClient.close);

    final dnsStore = AccountStore(MemorySecretStore());
    final dnsService = AccountService(
      store: dnsStore,
      devicePreferences: devicePreferences,
      syncPreferences: syncPreferences,
      now: () => clock,
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: dnsClient),
    );
    services.add(dnsService);
    await dnsService.setServerBaseUrl('http://server.test');
    await dnsService.register(
      identifier: 'mixed-refresh@example.com',
      password: password,
      code: '123456',
    );
    clock = clock.add(const Duration(hours: 2));
    await expectLater(dnsService.quota(), throwsA(isA<ServerProblem>()));
    expect(dnsCalls, 2);
    expect((await dnsStore.read())!.refreshRequestId, isNotNull);
  });
}

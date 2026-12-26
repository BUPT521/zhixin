import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/legal_document_service.dart';
import 'package:zhixin/application/update_check_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/data/cloud/telemetry_store.dart';
import 'package:zhixin/domain/models/account_models.dart';
import 'package:zhixin/platform/onboarding_store.dart';
import 'package:zhixin/platform/secure_secret_store.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/features/home_shell.dart';
import 'package:zhixin/ui/features/legal_document.dart';

import '../support/fake_server.dart';
import '../support/telemetry.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

class _RecordingHttpClient extends http.BaseClient {
  _RecordingHttpClient(this._inner);

  final http.Client _inner;
  final List<String> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add('${request.method} ${request.url.path}');
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

void main() {
  registerWorkspaceTests(disableTelemetry: false);

  late FakeServer server;
  late _RecordingHttpClient recording;
  late int updateChecks;

  setUp(() {
    server = FakeServer();
    recording = _RecordingHttpClient(server.client);
    updateChecks = 0;
    useFakeSecureStorage();
  });

  tearDown(() {
    recording.close();
  });

  UpdateCheckService countingUpdates() => UpdateCheckService(
    serverBaseUrl: () async => 'http://server.test',
    appVersion: '0.3.0+4',
    releaseTrustJson: '测试信任清单',
    fetchReleases: (_) async {
      updateChecks++;
      return const [];
    },
    verifySignature: ({required releaseTrustJson, required release}) async =>
        true,
  );

  Future<void> seedSignedInAutoSync() async {
    final seedServer = ServerClient(
      baseUrl: 'http://server.test',
      httpClient: server.client,
    );
    try {
      final tokens = await seedServer.register(
        identifier: 'legacy-consent@example.com',
        password: 'password123',
        code: '123456',
        deviceName: 'seed',
      );
      await seedServer.logout(tokens.accessToken);
      final loginTokens = await seedServer.login(
        identifier: 'legacy-consent@example.com',
        password: 'password123',
        deviceName: 'seed',
      );
      final origin = ServerClient.originOf('http://server.test');
      final session = AccountSession(
        userId: loginTokens.userId,
        serverOrigin: origin,
        accessToken: loginTokens.accessToken,
        refreshToken: loginTokens.refreshToken,
        accessExpiresAt: loginTokens.accessExpiresAt,
        refreshExpiresAt: loginTokens.refreshExpiresAt,
      );
      // 模拟直接挂载默认本地目录的预置会话与自动同步开启状态。
      final devicePrefs = DevicePreferencesStore(filesDir: directory.path);
      await devicePrefs.setServerBaseUrl('http://server.test');
      final syncPrefs = SyncPreferencesStore(filesDir: directory.path);
      await syncPrefs.setAutoSync(true);
      await AccountStore(SecureSecretStore()).save(session);
    } finally {
      seedServer.dispose();
    }
  }

  Future<void> pumpUntilCondition(
    WidgetTester tester,
    bool Function() condition, {
    int rounds = 400,
    required String reason,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (condition()) return;
    }
    fail('等待条件超时：$reason');
  }

  testWidgets('已登录停在外观时升级须知，同意后可直接完成引导并恢复同步', (tester) async {
    final store = OnboardingStore(directory.path);
    await tester.runAsync(() async {
      await disableTelemetryForTests(directory.path);
      await seedSignedInAutoSync();
      await store.write(
        const OnboardingRecord(
          termsVersion: kTermsVersion - 1,
          agreed: true,
          stage: OnboardingStage.appearance,
        ),
      );
      await tester.pumpWidget(
        ZhixinApp(
          signedIn: true,
          onboardingStore: store,
          onboardingRecord: await store.read(),
          updates: countingUpdates(),
          serverClientFactory: (base) =>
              ServerClient(baseUrl: base, httpClient: recording),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('用户须知与隐私政策已更新'), findsOneWidget);
    expect(scope!.networkAllowed, isFalse);
    expect(recording.requests, isEmpty);
    expect(updateChecks, 0);

    await tester.tap(find.text('本人已阅读并同意《用户须知》与《隐私政策》'));
    await tester.pump();
    await tester.tap(find.widgetWithText(forui.FButton, '同意并继续'));
    await pumpUntilCondition(
      tester,
      () => scope!.networkAllowed && find.text('选择外观').evaluate().isNotEmpty,
      reason: '同意新版须知后应在外观页继续',
    );
    await tester.runAsync(() async {
      final record = await store.read();
      expect(record.consentCurrent, isTrue);
      expect(record.completed, isFalse);
      expect(
        (await scope!.accountServices.account.snapshot()).signedIn,
        isTrue,
      );
    });
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.widgetWithText(forui.FButton, '完成'));
    await pumpUntilCondition(
      tester,
      () =>
          find.byType(HomeShell).evaluate().isNotEmpty &&
          recording.requests.contains('GET /v2/sync/state'),
      reason: '完成引导后应使用原有会话恢复同步，无需重启',
    );
    expect(recording.requests, isNot(contains('POST /v1/auth/login')));
    await tester.runAsync(() async {
      final record = await store.read();
      expect(record.completed, isTrue);
      expect(record.consentCurrent, isTrue);
    });
  });

  testWidgets('已登录且开启自动同步的旧账号在条款更新后离线写入，补同意前零请求，补同意后同步一次', (tester) async {
    await tester.runAsync(() async {
      await disableTelemetryForTests(directory.path);
      await seedSignedInAutoSync();
    });

    await tester.runAsync(() async {
      await tester.pumpWidget(
        ZhixinApp(
          onboardingStore: OnboardingStore(directory.path),
          onboardingRecord: const OnboardingRecord(
            completed: true,
            termsVersion: kTermsVersion - 1,
            agreed: true,
          ),
          updates: countingUpdates(),
          serverClientFactory: (base) =>
              ServerClient(baseUrl: base, httpClient: recording),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });

    await pumpUntilCondition(
      tester,
      () => find.text('用户须知与隐私政策已更新').evaluate().isNotEmpty,
      reason: '旧账号应弹出更新协议对话框',
    );

    // 预置为已建立过同步基线的旧账号，同意前离线写入不应触发同步。
    await tester.runAsync(() async {
      await scope!.testing.db.execute(
        "INSERT OR REPLACE INTO app_meta(key, value, updated_at) VALUES('sync_generation', '1', '2026-12-01T00:00:00.000Z')",
      );
      await scope!.testing.db.execute(
        "INSERT OR REPLACE INTO app_meta(key, value, updated_at) VALUES('sync_last_seq', '0', '2026-12-01T00:00:00.000Z')",
      );
      await scope!.testing.tasks.createGoal(title: '未同意更新前离线写入');
      await Future<void>.delayed(const Duration(milliseconds: 800));
    });
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    expect(recording.requests, isEmpty, reason: '未同意新版须知前，写库和预读都不得发出任何同步或额度请求');
    expect(updateChecks, 0);

    // 同意更新后的须知：恢复自动同步（只推一次）与更新检查。
    await tester.tap(find.text('本人已阅读并同意《用户须知》与《隐私政策》'));
    await tester.pump();
    await tester.tap(find.widgetWithText(forui.FButton, '同意并继续'));
    await pumpUntilCondition(
      tester,
      () =>
          recording.requests.contains('POST /v2/sync/push') && updateChecks > 0,
      reason: '补同意后应恢复自动同步并补做更新检查',
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    expect(
      recording.requests.where((r) => r == 'POST /v2/sync/push'),
      hasLength(1),
    );
    expect(updateChecks, 1);
  });

  testWidgets('本机模式下写库与切到我的均零请求，从须知页补同意后恢复上报、更新与同步', (tester) async {
    await tester.runAsync(() async {
      final telemetry = TelemetryStore(filesDir: directory.path);
      await telemetry.markNoticeSeen();
      await telemetry.setEnabled(true);
    });

    await tester.runAsync(() async {
      await tester.pumpWidget(
        ZhixinApp(
          onboardingStore: OnboardingStore(directory.path),
          onboardingRecord: const OnboardingRecord(
            completed: true,
            termsVersion: kTermsVersion,
            agreed: false,
          ),
          updates: countingUpdates(),
          serverClientFactory: (base) =>
              ServerClient(baseUrl: base, httpClient: recording),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });

    await pumpUntilCondition(
      tester,
      () => find.byType(HomeShell).evaluate().isNotEmpty,
      reason: '曾经选过本机模式直接进入首页',
    );

    await tester.runAsync(() async {
      await scope!.testing.tasks.createGoal(title: '本机模式新增目标');
      await Future<void>.delayed(const Duration(milliseconds: 800));
    });
    await tester.pump(const Duration(seconds: 6));
    expect(recording.requests, isEmpty);
    expect(updateChecks, 0);

    // 打开用户须知页并点“同意并恢复联网”。
    final homeContext = tester.element(find.byType(HomeShell));
    unawaited(
      Navigator.of(homeContext).push(
        MaterialPageRoute<void>(
          builder: (_) => LegalDocumentPage.terms(
            source: _InlineLegalSource('# 用户须知\n\n本地优先。'),
          ),
        ),
      ),
    );
    await pumpUntilCondition(
      tester,
      () => find.text('同意并恢复联网').evaluate().isNotEmpty,
      reason: '须知页底部应展示同意并恢复联网按钮',
    );
    expect(recording.requests, isEmpty);

    await tester.scrollUntilVisible(
      find.text('同意并恢复联网'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('同意并恢复联网'));
    await pumpUntilCondition(
      tester,
      () =>
          recording.requests.contains('POST /v1/telemetry/active') &&
          updateChecks == 1,
      reason: '设置/须知页补同意后应触发一次匿名上报与更新检查',
    );
    expect(
      recording.requests.where((r) => r == 'POST /v1/telemetry/active'),
      hasLength(1),
    );
  });

  testWidgets('已登录未同意时打开我的与账号页零请求，经须知页补同意后恢复一次同步', (tester) async {
    await tester.runAsync(() async {
      await disableTelemetryForTests(directory.path);
      await seedSignedInAutoSync();
    });

    await tester.runAsync(() async {
      await tester.pumpWidget(
        ZhixinApp(
          onboardingStore: OnboardingStore(directory.path),
          onboardingRecord: const OnboardingRecord(
            completed: true,
            termsVersion: kTermsVersion,
            agreed: false,
          ),
          updates: countingUpdates(),
          serverClientFactory: (base) =>
              ServerClient(baseUrl: base, httpClient: recording),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });

    await pumpUntilCondition(
      tester,
      () => find.byType(HomeShell).evaluate().isNotEmpty,
      reason: '进入首页',
    );

    await tester.runAsync(() async {
      await scope!.testing.db.execute(
        "INSERT OR REPLACE INTO app_meta(key, value, updated_at) VALUES('sync_generation', '1', '2026-12-01T00:00:00.000Z')",
      );
      await scope!.testing.db.execute(
        "INSERT OR REPLACE INTO app_meta(key, value, updated_at) VALUES('sync_last_seq', '0', '2026-12-01T00:00:00.000Z')",
      );
      await scope!.testing.tasks.createGoal(title: '设置补同意前写入');
    });

    // 切换到“我的”并打开账号页：未同意前零请求，账号页显示去同意引导。
    await tester.tap(find.text(tabMine).last);
    await settle(tester);
    final mineContext = tester.element(find.byType(HomeShell));
    unawaited(
      Navigator.of(mineContext)
          .push(MaterialPageRoute<void>(builder: (_) => const AccountPage())),
    );
    await pumpUntilCondition(
      tester,
      () => find.text('查看并同意用户须知').evaluate().isNotEmpty,
      reason: '已登录但未同意时账号页应展示同意须知引导',
    );
    await tester.pump(const Duration(seconds: 6));
    expect(recording.requests, isEmpty);
    expect(updateChecks, 0);

    // 从须知页补同意：恢复一次同步推送。
    unawaited(
      Navigator.of(tester.element(find.byType(AccountPage))).push(
        MaterialPageRoute<void>(
          builder: (_) => LegalDocumentPage.terms(
            source: _InlineLegalSource('# 用户须知\n\n本地优先。'),
          ),
        ),
      ),
    );
    await pumpUntilCondition(
      tester,
      () => find.text('同意并恢复联网').evaluate().isNotEmpty,
      reason: '须知页底部应展示同意并恢复联网按钮',
    );
    await tester.scrollUntilVisible(
      find.text('同意并恢复联网'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('同意并恢复联网'));
    await pumpUntilCondition(
      tester,
      () =>
          recording.requests.contains('POST /v2/sync/push') &&
          updateChecks == 1,
      reason: '须知页补同意后应恢复一次同步并触发更新检查',
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    expect(
      recording.requests.where((r) => r == 'POST /v2/sync/push'),
      hasLength(1),
    );
  });
}

class _InlineLegalSource implements LegalDocumentSource {
  _InlineLegalSource(this._text);

  final String _text;

  @override
  Uri? get lastUri => Uri.parse('http://server.test/legal/terms');

  @override
  Future<String> load(LegalDocumentKind kind) async => _text;
}

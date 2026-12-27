// 语义索引设置页的保存前校验、来源切换、首读失败与清空索引。
//
// 知新服务的模型列表、维度与保存范围分别覆盖：模型列表由服务端给出，维度由
// 服务端给出或自己填，保存范围只有知新服务需要选；本机哈希不联网，不受来源
// 限制。知新服务的登录与嵌入请求本身由 embedding_server_source_test.dart 覆盖。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/embedding_settings.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/vector/embedding_config_store.dart';
import 'package:zhixin/domain/models/embedding_config.dart';
import 'package:zhixin/ui/features/embedding_settings_page.dart';
import 'package:zhixin/ui/design/zhixin_switch.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 读或写会失败的嵌入设置服务：页面据此走首读失败与保存失败的说明。
class _FlakyEmbedding extends EmbeddingSettingsService {
  _FlakyEmbedding(EmbeddingSettingsService base)
    : super(
        store: base.store,
        index: base.index,
        serverEndpoint: base.serverEndpoint,
      );

  bool failRead = false;
  bool failSave = false;

  @override
  Future<EmbeddingConfig?> read() async {
    if (failRead) throw StateError('模拟读取语义索引设置失败');
    return super.read();
  }

  @override
  Future<void> save(EmbeddingConfig config) async {
    if (failSave) throw StateError('模拟保存语义索引设置失败');
    return super.save(config);
  }
}

/// 转发到假服务端；模型列表换成用例给的那一份。
http.Client _modelsClient(
  FakeServer server,
  List<Map<String, Object?>> models,
  bool Function()? failModels,
) => MockClient((request) async {
  if (request.url.path == '/v1/llm/models') {
    if (failModels?.call() == true) {
      throw http.ClientException('模拟离线');
    }
    return http.Response.bytes(
      utf8.encode(jsonEncode({'object': 'list', 'data': models})),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
  final copy = http.Request(request.method, request.url)
    ..headers.addAll(request.headers)
    ..bodyBytes = request.bodyBytes;
  return http.Response.fromStream(await server.client.send(copy));
});

void main() {
  registerWorkspaceTests();
  late FakeServer server;
  late Map<String, String> secrets;

  setUp(() {
    secrets = useFakeSecureStorage();
    server = FakeServer();
  });

  /// 装应用根，按需要登录，再推入语义索引页并等首读结束。
  Future<void> openPage(
    WidgetTester tester, {
    required bool signIn,
    List<Map<String, Object?>>? models,
    bool Function()? failModels,
    EmbeddingSettingsService Function(EmbeddingSettingsService base)? replace,
  }) async {
    final navigator = GlobalKey<NavigatorState>();
    final appScope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(400, 1900),
      serverClientFactory: (baseUrl) => ServerClient(
        baseUrl: baseUrl,
        httpClient: models == null
            ? server.client
            : _modelsClient(server, models, failModels),
      ),
    );
    scope = appScope;
    if (replace != null) {
      final current = appScope.services;
      final edit = replace(current.settings.embedding);
      appScope.testing.replaceServices(
        AppServices(
          chat: current.chat,
          study: current.study,
          library: current.library,
          memory: current.memory,
          settings: SettingsServices(
            edit: current.settings.edit,
            embedding: edit,
            personas: current.settings.personas,
            aiFactory: current.settings.aiFactory,
          ),
          data: current.data,
          account: current.account,
        ),
      );
    }
    if (signIn) {
      await tester.runAsync(
        () => appScope.accountServices.account.register(
          identifier: 'embed@example.com',
          password: 'password123',
          code: '123456',
        ),
      );
    }
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const EmbeddingSettingsPage()),
    );
    await waitFor(tester, find.text('索引状态'), rounds: 200);
  }

  /// 选嵌入来源：点开下拉框，再点浮层里的选项。
  Future<void> pickProvider(WidgetTester tester, String label) async {
    final select = find.ancestor(
      of: find.text('嵌入来源'),
      matching: find.byWidgetPredicate(
        (widget) => widget is forui.FSelect<String>,
      ),
    );
    await tester.ensureVisible(select);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: select, matching: find.byType(EditableText)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  Future<void> enableIndex(WidgetTester tester) async {
    await tester.ensureVisible(find.byType(ZhixinSwitch));
    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinSwitch),
        matching: find.text('启用语义索引'),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester) async {
    final button = find.text('保存并更新索引');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pump();
  }

  /// 保存之后写进安全存储的配置；还没写过时为空。
  Map<String, Object?>? storedConfig() {
    final raw = secrets[EmbeddingConfigStore.storageKey];
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, Object?>;
  }

  testWidgets('本机哈希不选发送范围也能保存，换回知新服务时先要求登录', (tester) async {
    await openPage(tester, signIn: false);
    expect(find.textContaining('还没有登录。知新服务用登录账号'), findsOneWidget);

    await enableIndex(tester);
    // 本机哈希不联网，页面上不再出现发送范围。
    await pickProvider(tester, '本机哈希（不联网，效果有限）');
    expect(find.text('本机哈希不联网，不需要选择发送范围。'), findsOneWidget);
    expect(find.textContaining('后台更新索引时'), findsNothing);
    expect(find.text('本机全部记录'), findsNothing);

    await save(tester);
    await waitFor(tester, find.textContaining('没有需要更新的来源'), rounds: 300);
    final stored = storedConfig()!;
    expect(stored['provider'], 'local');
    expect(stored['enabled'], isTrue);
    expect(stored['share_scope'], 'off', reason: '本机哈希不记录发送范围');

    // 换回知新服务：未登录时说明要先登录，列表里的配置没有被替换。
    await pickProvider(tester, '知新服务（登录账号）');
    expect(find.textContaining('还没有登录。知新服务用登录账号'), findsOneWidget);
    await save(tester);
    await waitFor(tester, find.textContaining('知新服务要先登录'), rounds: 200);
    expect(storedConfig(), stored);

    // 选了“仅选定的材料”也算选了一个范围，未登录仍会在保存时被拦下；
    // 还没有材料时先说明怎么导入。
    await tester.tap(find.text('仅选定的材料'));
    await tester.pumpAndSettle();
    await waitFor(tester, find.textContaining('还没有材料；可以先在记录里导入材料'));
    await save(tester);
    await waitFor(tester, find.textContaining('知新服务要先登录'), rounds: 200);
    expect(find.textContaining('需要明确选择可发送的原文范围'), findsNothing);
  });

  testWidgets('缩小发送范围或关闭后，手动更新和测试不会继续沿用旧的在线设置', (tester) async {
    secrets[EmbeddingConfigStore.storageKey] = jsonEncode(
      const EmbeddingConfig(
        enabled: true,
        provider: 'server',
        model: 'zhixin-embedding-v2',
        dim: 4,
        shareScope: EmbeddingShareScope.all,
      ).toJson(),
    );
    await openPage(tester, signIn: true);
    await waitFor(tester, find.text('向量维度 4，由服务端给出。'));
    void expectManualActions(bool enabled) {
      for (final label in ['更新索引', '测试查询']) {
        final button = tester.widget<forui.FButton>(
          find.widgetWithText(forui.FButton, label),
        );
        expect(button.onPress != null, enabled, reason: label);
      }
    }

    expectManualActions(true);
    await tester.tap(find.text('不发送原文'));
    await tester.pumpAndSettle();
    expectManualActions(false);
    expect(find.textContaining('后台仍按原设置更新'), findsOneWidget);
    await tester.tap(find.text('本机全部记录'));
    await tester.pumpAndSettle();
    expectManualActions(true);
    await enableIndex(tester);
    expectManualActions(false);
    expect(storedConfig()!['enabled'], isTrue);
  });

  testWidgets('服务端没有给出维度时自己填，越界就地说明，填对了才保存', (tester) async {
    await openPage(
      tester,
      signIn: true,
      models: const [
        {'id': 'zhixin-chat', 'object': 'model', 'kind': 'chat'},
        {'id': 'zhixin-embedding-v2', 'object': 'model', 'kind': 'embedding'},
      ],
    );
    await waitFor(tester, find.text('zhixin-embedding-v2'), rounds: 300);
    expect(find.textContaining('由服务端给出'), findsNothing, reason: '没有维度时留空给用户填');

    await enableIndex(tester);
    await tester.tap(find.text('本机全部记录'));
    await tester.pumpAndSettle();

    final dim = find.descendant(
      of: find.widgetWithText(forui.FTextField, '向量维度'),
      matching: find.byType(EditableText),
    );
    await tester.ensureVisible(dim);
    for (final input in ['0', '5000']) {
      await tester.enterText(dim, input);
      await save(tester);
      await waitFor(tester, find.textContaining('向量维度需要是 1 到 4096 之间的整数'));
      expect(storedConfig(), isNull, reason: '维度越界时没有写配置');
    }

    await tester.enterText(dim, '8');
    await save(tester);
    await waitFor(tester, find.textContaining('没有需要更新的来源'), rounds: 300);
    final stored = storedConfig()!;
    expect(stored['provider'], 'server');
    expect(stored['model'], 'zhixin-embedding-v2');
    expect(stored['dim'], 8);
    expect(stored['share_scope'], 'all');
  });

  testWidgets('模型列表离线时就地重试，保留未保存的开关和发送范围', (tester) async {
    var offline = true;
    await openPage(
      tester,
      signIn: true,
      models: const [
        {'id': 'test-embedding', 'object': 'model', 'kind': 'embedding'},
      ],
      failModels: () => offline,
    );
    final error = find.textContaining('暂时无法读取服务端的嵌入模型');
    await waitFor(tester, error, rounds: 300);
    expect(find.textContaining('服务端暂时没有可用的嵌入模型'), findsNothing);
    await enableIndex(tester);
    await tester.tap(find.text('本机全部记录'));
    await tester.pumpAndSettle();
    final button = find.widgetWithText(forui.FButton, '保存并更新索引');
    expect(tester.widget<forui.FButton>(button).onPress, isNull);

    offline = false;
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await waitFor(tester, find.text('test-embedding'), rounds: 300);
    expect(error, findsNothing);
    await save(tester);
    await waitFor(tester, find.textContaining('没有需要更新的来源'), rounds: 300);
    final stored = storedConfig()!;
    expect(stored['enabled'], isTrue);
    expect(stored['share_scope'], 'all');
    expect(stored['model'], 'test-embedding');
  });

  testWidgets('服务端没有嵌入模型时说明，保存时要求先选模型', (tester) async {
    await openPage(
      tester,
      signIn: true,
      models: const [
        {'id': 'zhixin-chat', 'object': 'model', 'kind': 'chat'},
      ],
    );
    await waitFor(tester, find.textContaining('服务端暂时没有可用的嵌入模型'), rounds: 300);

    await enableIndex(tester);
    await tester.tap(find.text('本机全部记录'));
    await tester.pumpAndSettle();
    await save(tester);
    await waitFor(tester, find.textContaining('请先选择一个服务端提供的嵌入模型'));
    expect(storedConfig(), isNull);
  });

  testWidgets('首读失败时页顶说明并给重试，保存失败之后重试可以存下', (tester) async {
    late _FlakyEmbedding flaky;
    await openPage(
      tester,
      signIn: false,
      replace: (base) => flaky = _FlakyEmbedding(base)..failRead = true,
    );
    await waitFor(tester, find.textContaining('读取语义索引设置没有完成'), rounds: 300);
    expect(find.textContaining('可以重新打开这一页'), findsOneWidget);

    final button = find.widgetWithText(forui.FButton, '保存并更新索引');
    expect(tester.widget<forui.FButton>(button).onPress, isNull);

    // 读恢复正常之后重试：页面回到正常内容，不再停在失败说明上。
    flaky.failRead = false;
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await waitForGone(tester, find.textContaining('读取语义索引设置没有完成'));
    // 重试先回到骨架，读完再换回正文；等正文里的开关出现再往下走。
    await waitFor(tester, find.text('启用语义索引'), rounds: 300);

    // 保存失败：说明留在页面上，写进存储的配置没有变化。
    flaky.failSave = true;
    await enableIndex(tester);
    await pickProvider(tester, '本机哈希（不联网，效果有限）');
    await save(tester);
    await waitFor(tester, find.textContaining('保存语义索引设置没有完成'));
    expect(find.textContaining('请稍后再试'), findsOneWidget);
    expect(storedConfig(), isNull);

    flaky.failSave = false;
    await save(tester);
    await waitFor(tester, find.textContaining('没有需要更新的来源'), rounds: 300);
    expect(storedConfig()!['provider'], 'local');
  });
}

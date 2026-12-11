import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/vector/embedding_config_store.dart';
import 'package:zhixin/domain/models/embedding_config.dart';
import 'package:zhixin/ui/embedding_settings_page.dart';
import 'package:zhixin/ui/zhixin_switch.dart';

import '../support/app_scope_teardown.dart';
import '../support/fake_server.dart';
import '../support/telemetry.dart';
import '../support/ui_harness.dart';

/// 语义索引页选择知新服务：未登录时说明要先登录，登录之后从服务端的嵌入模型
/// 里选，维度由服务端给出，保存的配置不带地址与令牌；来源选择只有知新服务与
/// 本机哈希。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late Map<String, String> secrets;
  late FakeServer server;
  AppScopeState? scope;
  final previewKey = GlobalKey();

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('zhixin-embed-server-');
    await disableTelemetryForTests(directory.path);
    // 安全存储按键保存：登录会话与嵌入配置都要在页面之间读得回来。
    secrets = useFakeSecureStorage();
    server = FakeServer();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => directory.path,
    );
  });

  tearDown(() async {
    await closeAppScope(scope, directory);
    scope = null;
  });

  Future<void> preview(WidgetTester tester, String name) async {
    final target = Platform.environment['ZHIXIN_UI_PREVIEW_DIR'];
    if (target == null) return;
    final boundary =
        previewKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(target).create(recursive: true);
      await File('$target/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  /// 先装应用根，登录（可选）之后再推入语义索引页，让页面首读拿到登录状态。
  Future<void> openPage(WidgetTester tester, {required bool signIn}) async {
    final navigator = GlobalKey<NavigatorState>();
    final appScope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 1700),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
      repaintKey: previewKey,
    );
    scope = appScope;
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
    await waitFor(tester, find.text('索引状态'), rounds: 100);
  }

  /// 预先存一份选了知新服务的配置，页面打开时就停在这一来源上。
  void storeServerConfig({String model = ''}) {
    secrets[EmbeddingConfigStore.storageKey] = jsonEncode(
      EmbeddingConfig(
        enabled: false,
        provider: 'server',
        model: model,
        dim: 1024,
      ).toJson(),
    );
  }

  testWidgets('未登录时选择知新服务，说明要先登录，保存被拦下', (tester) async {
    storeServerConfig();
    await openPage(tester, signIn: false);

    await waitFor(tester, find.textContaining('还没有登录。知新服务用登录账号'), rounds: 100);
    expect(find.text('知新服务（登录账号）'), findsOneWidget);
    expect(find.text('接口地址'), findsNothing, reason: '知新服务不需要填地址');
    expect(find.textContaining('自填'), findsNothing, reason: '不再提供自填接口');
    expect(find.text('API Key'), findsNothing);
    await preview(tester, 'embedding-server-signed-out');

    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinSwitch),
        matching: find.text('启用语义索引'),
      ),
    );
    await tester.pump();
    final save = find.text('保存并更新索引');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await waitFor(tester, find.textContaining('知新服务要先登录'), rounds: 100);
  });

  testWidgets('登录之后从服务端的嵌入模型里选，维度由服务端给出', (tester) async {
    storeServerConfig(model: 'zhixin-embedding');
    await openPage(tester, signIn: true);

    await waitFor(tester, find.text('zhixin-embedding（4 维）'), rounds: 100);
    expect(find.text('zhixin-chat'), findsNothing, reason: '聊天模型不进嵌入选项');
    expect(find.text('向量维度 4，由服务端给出。'), findsOneWidget);
    await preview(tester, 'embedding-server-signed-in');

    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinSwitch),
        matching: find.text('启用语义索引'),
      ),
    );
    await tester.pump();
    final all = find.text('本机全部记录');
    await tester.ensureVisible(all);
    await tester.tap(all);
    await tester.pump();
    final save = find.text('保存并更新索引');
    await tester.ensureVisible(save);
    await tester.tap(save);
    // 保存之后接着更新索引；测试环境里向量库是否打得开与这里无关，只核对
    // 写进安全存储的配置。
    await waitFor(tester, find.textContaining('设置已经保存'), rounds: 100);

    final stored = jsonDecode(
      secrets[EmbeddingConfigStore.storageKey]!,
    ) as Map<String, Object?>;
    expect(stored['provider'], 'server');
    expect(stored['model'], 'zhixin-embedding');
    expect(stored['dim'], 4);
    expect(stored.containsKey('base_url'), isFalse, reason: '不再保存接口地址');
    expect(stored.containsKey('api_key'), isFalse, reason: '访问令牌不写进配置');
    await preview(tester, 'embedding-server-saved');
  });
}

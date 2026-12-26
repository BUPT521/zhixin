import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/platform/app_info.dart';
import 'package:zhixin/ui/features/developer_page.dart';
import 'package:zhixin/ui/features/model_api_keys_page.dart';
import 'package:zhixin/ui/features/settings_page.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_select.dart';

import '../support/fake_server.dart';
import 'workspace_support.dart';

/// 等界面出现或消失；整库测试并行跑时读取会慢，轮次按用途给足。
Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 600,
}) async {
  for (var frame = 0; frame < rounds && !ready(); frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

/// 开发者页自己的滚动区域；与设置页分开取，避免两个页面的 Scrollable 混在一起。
Finder _developerScrollable() => find
    .descendant(
      of: find.byType(DeveloperPage),
      matching: find.byType(Scrollable),
    )
    .first;

void main() {
  registerWorkspaceTests();

  testWidgets('连点关于页版本号七次才开启开发者模式', (tester) async {
    await openApp(tester, size: const Size(430, 1300));
    final account = scope!.accountServices.account;
    expect(await tester.runAsync(account.developerMode), isFalse);

    // 默认设置页没有开发者模式入口，也没有语义索引。
    Future<void> openSettings() async {
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
      await _waitUntil(
        tester,
        () => find
            .descendant(
              of: find.byType(SettingsPage),
              matching: find.byType(Scrollable),
            )
            .evaluate()
            .isNotEmpty,
      );
      await settle(tester);
    }

    await openSettings();
    expect(find.widgetWithText(GroupRow, '开发者模式'), findsNothing);
    expect(find.text('语义索引'), findsNothing);

    // 回到“我的”，进入关于页，先点六次：还没有写入设备。
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    await openMineEntry(tester, '关于');
    final version = find.text('版本 $appVersionLabel');
    await _waitUntil(tester, () => version.evaluate().isNotEmpty);
    await settle(tester);
    for (var tap = 0; tap < 6; tap++) {
      await tester.tap(version);
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(await tester.runAsync(account.developerMode), isFalse);

    // 第七次点按之后写入设备。
    await tester.tap(version);
    await tester.pump(const Duration(milliseconds: 40));
    bool? mode;
    for (var round = 0; round < 600; round++) {
      await tester.pump(const Duration(milliseconds: 50));
      mode = await tester.runAsync(account.developerMode);
      if (mode == true) break;
    }
    expect(mode, isTrue);

    // 回到“我的”再进设置，页底出现一行入口。
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    await openSettings();
    final entry = find.widgetWithText(GroupRow, '开发者模式');
    await tester.scrollUntilVisible(
      entry,
      200,
      scrollable: settingsScrollable(),
    );
    await tester.pumpAndSettle();
    expect(entry, findsOneWidget);
    expect(find.text('语义索引'), findsNothing);
  });

  testWidgets('开发者页面管理服务地址、密钥、模型与语义索引', (tester) async {
    const customAddress = 'https://zhixin.example.test';
    final checked = <String>[];
    final backend = MockClient((request) async {
      if (request.url.path != '/readyz') return http.Response('', 404);
      expect(request.headers['authorization'], isNull);
      checked.add(request.url.origin);
      final status = request.url.origin == customAddress ? 'ready' : 'other';
      return http.Response(
        jsonEncode({
          'status': status,
          'schema_version': zhixinSchemaVersion,
          'sync_protocol_version': zhixinSyncProtocolVersion,
        }),
        200,
      );
    });
    addTearDown(backend.close);
    await openApp(
      tester,
      size: const Size(430, 1300),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: backend),
    );
    final account = scope!.accountServices.account;
    final originalAddress = await tester.runAsync(account.serverBaseUrl);
    await tester.runAsync(() => account.setDeveloperMode(true));

    await openMineEntry(tester, '设置');
    final entry = find.widgetWithText(GroupRow, '开发者模式');
    // 设置页的解锁状态从设备文件异步读回；读取完成之前页底还没有这一行。
    // 边滚边给真实异步留出时间，不假设它已在首帧建好。
    for (var step = 0; step < 40 && entry.evaluate().isEmpty; step++) {
      await tester.drag(settingsScrollable(), const Offset(0, -260));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(entry, findsOneWidget);
    await Scrollable.ensureVisible(tester.element(entry), alignment: 0.4);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await settle(tester);
    expect(find.byType(DeveloperPage), findsOneWidget);

    final address = find.widgetWithText(GroupRow, '知新服务地址');
    final keys = find.widgetWithText(GroupRow, '知新 API Key');
    final semantic = find.widgetWithText(GroupRow, '语义索引');
    final model = find.widgetWithText(forui.FTextField, '模型名');
    await _waitUntil(tester, () => address.evaluate().isNotEmpty, rounds: 1000);
    expect(keys, findsOneWidget);
    expect(semantic, findsOneWidget);
    // 状态卡上也写一次索引是否启用，两处都写“未启用”。
    expect(find.text('未启用'), findsNWidgets(2));

    // 改地址：先输错一次，就地说不可用，原地址不变。
    await tester.tap(address);
    await settle(tester);
    final field = find.descendant(
      of: find.widgetWithText(forui.FTextField, '实例地址'),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, 'https://provider.example.test');
    await tester.tap(find.text('保存地址'));
    await settle(tester);
    expect(find.text('该地址没有可用的知新服务'), findsOneWidget);
    expect(await tester.runAsync(account.serverBaseUrl), originalAddress);

    await tester.enterText(field, customAddress);
    await tester.tap(find.text('保存地址'));
    await _waitUntil(tester, () => field.evaluate().isEmpty, rounds: 1000);
    await settle(tester);
    expect(await tester.runAsync(account.serverBaseUrl), customAddress);
    expect(checked, ['https://provider.example.test', customAddress]);

    // 模型配置在这页里，不在设置页。
    await tester.scrollUntilVisible(
      model,
      200,
      scrollable: _developerScrollable(),
    );
    expect(model, findsOneWidget);
    // 状态卡与模型名输入框各写一次当前模型。
    expect(find.text('zhixin-chat'), findsNWidgets(2));

    // 上下文上限是一列选项，填的值不在给出的几档里时单独补一档。
    final window = find.byType(ZhixinSelect<int>);
    await tester.scrollUntilVisible(
      window,
      200,
      scrollable: _developerScrollable(),
    );
    expect(find.text('65536（默认）'), findsOneWidget);

    // 关闭开发者模式：确认之后回到设置页，入口收起，已保存的地址继续生效。
    final close = find.widgetWithText(GroupRow, '关闭开发者模式');
    await tester.scrollUntilVisible(
      close,
      200,
      scrollable: _developerScrollable(),
    );
    // 滚动停下来之后再点，带惯性时这一行还在标题栏底下，点不到。
    await tester.pumpAndSettle();
    await tester.tap(close);
    await settle(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '关闭'));
    await _waitUntil(
      tester,
      () => find.byType(SettingsPage).evaluate().length == 1,
      rounds: 600,
    );
    await settle(tester);
    expect(find.byType(SettingsPage), findsOneWidget);
    // 回到设置页之后还要重读一次解锁状态，读完入口才收起。
    for (var round = 0; round < 600; round++) {
      if (find.widgetWithText(GroupRow, '开发者模式').evaluate().isEmpty) break;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
    expect(find.widgetWithText(GroupRow, '开发者模式'), findsNothing);
    expect(await tester.runAsync(account.developerMode), isFalse);
    expect(await tester.runAsync(account.serverBaseUrl), customAddress);
  });

  testWidgets('API Key 页写出当前实例的调用地址', (tester) async {
    const customAddress = 'https://zhixin.example.test';
    final server = FakeServer();
    await openApp(
      tester,
      size: const Size(430, 1300),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl(customAddress);
      await account.register(
        identifier: 'api-keys@example.com',
        password: 'password123',
        code: '123456',
      );
    });
    await settle(tester);

    Finder urlText(String value) => find.byWidgetPredicate(
      (widget) => widget is SelectableText && widget.data == value,
      description: '调用地址 $value',
    );
    final chatUrl = '$customAddress/v1/open/responses';
    final embeddingUrl = '$customAddress/v1/open/embeddings';

    // 设置页的入口要先登录，这里直接推入页面，只核对页面写出的地址。
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(builder: (_) => const ModelApiKeysPage()),
        );
    await settle(tester);
    await _waitUntil(tester, () => urlText(chatUrl).evaluate().isNotEmpty);

    expect(find.widgetWithText(SectionHeading, '调用地址'), findsOneWidget);
    expect(urlText(chatUrl), findsOneWidget);
    expect(urlText(embeddingUrl), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '复制对话地址'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '复制嵌入地址'), findsOneWidget);
  });
}

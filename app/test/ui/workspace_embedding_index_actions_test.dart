// 语义索引页的三个索引动作：更新索引、固定查询与清空索引。
//
// 用例先往安全存储里放一份启用中的本机哈希配置：应用根启动时把它应用给索引
// 服务，页面读到的索引状态是“已启用”，这三个动作才可点。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/vector/embedding_config_store.dart';
import 'package:zhixin/domain/models/embedding_config.dart';
import 'package:zhixin/ui/features/embedding_settings_page.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();
  late FakeServer server;

  setUp(() {
    server = FakeServer();
  });

  testWidgets('更新索引、固定查询与清空索引：清空先确认，取消不动，确认之后状态改写', (tester) async {
    final secrets = <String, String>{
      EmbeddingConfigStore.storageKey: jsonEncode(
        const EmbeddingConfig(
          enabled: true,
          provider: 'local',
          dim: 1024,
        ).toJson(),
      ),
    };
    useFakeSecureStorage(secrets);
    final navigator = GlobalKey<NavigatorState>();
    final appScope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(400, 1900),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    scope = appScope;
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const EmbeddingSettingsPage()),
    );
    await waitFor(tester, find.text('索引状态'), rounds: 200);
    await waitFor(tester, find.text('已启用'), rounds: 200);

    await tester.ensureVisible(find.text('更新索引'));
    await tester.tap(find.text('更新索引'));
    await waitFor(tester, find.textContaining('没有需要更新的来源'), rounds: 300);

    // 固定查询走一遍完整检索：嵌入、查索引与核对来源都按当前数据回答。
    await tester.ensureVisible(find.text('测试查询'));
    await tester.tap(find.text('测试查询'));
    Finder probeResult() => find.byWidgetPredicate(
      (widget) =>
          widget is Text &&
          (widget.data ?? '').startsWith('测试查询') &&
          widget.data!.length > 6,
    );
    await waitFor(tester, probeResult(), rounds: 400);
    await tester.pumpAndSettle();
    final probe = tester.widget<Text>(probeResult()).data!;
    expect(probe, contains('测试查询成功，找到'), reason: '本机哈希与空索引也能完成一次固定查询');
    expect(find.text('0 条片段'), findsOneWidget);
    expect(probe, isNot(contains('条片段')), reason: '片段数已在索引状态中显示');

    await tester.ensureVisible(find.text('清空索引'));
    await tester.tap(find.text('清空索引'));
    await waitFor(tester, find.text('清空语义索引'));
    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.textContaining('语义索引已清空'), findsNothing);

    await tester.tap(find.text('清空索引'));
    await waitFor(tester, find.text('清空语义索引'));
    await tester.tap(find.widgetWithText(forui.FButton, '清空'));
    await waitFor(tester, find.textContaining('语义索引已清空'));
    expect(find.textContaining('语义索引已清空。'), findsOneWidget);
  });
}

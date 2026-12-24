import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/update_check_service.dart';
import 'package:zhixin/data/cloud/release_verification.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/ui/features/settings_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 设置页的手动“检查更新”：已是最新、有更新与检查失败三种结果。
void main() {
  registerWorkspaceTests();

  final hash = releaseSha256Hex(utf8.encode('zhixin apk bytes'));

  setUp(() async {
    useFakeSecureStorage();
  });

  UpdateCheckService service({
    List<ServerRelease> releases = const [],
    Future<void>? gate,
    bool failFetch = false,
    bool signatureValid = true,
  }) => UpdateCheckService(
    serverBaseUrl: () async => 'http://server.test',
    appVersion: '0.1.1-dev+2',
    releaseTrustJson: '测试信任清单',
    fetchReleases: (_) async {
      if (gate != null) await gate;
      if (failFetch) throw const ServerProblem.offline('测试断网');
      return releases;
    },
    verifySignature: ({required releaseTrustJson, required release}) async =>
        signatureValid,
  );

  ServerRelease release({
    String version = '0.2.0',
    int build = 1,
    String minVersion = '0.1.0',
  }) => ServerRelease(
    platform: 'android',
    version: version,
    build: build,
    url: 'https://example.test/zhixin.apk',
    sha256: hash,
    signature: 'c2lnbmF0dXJl',
    minVersion: minVersion,
    notes: '登录、云端备份与同步',
  );

  Future<void> pumpSettings(
    WidgetTester tester,
    UpdateCheckService updates, {
    ValueNotifier<bool>? networkAllowed,
  }) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 1600),
      networkAllowed: networkAllowed,
      home: SettingsPage(updates: updates),
    );
    // 首读期间是骨架，等外观一节出现再操作。
    await waitFor(tester, find.text('外观'), rounds: 100);
  }

  Future<void> tapCheckUpdates(WidgetTester tester) async {
    final tile = find.text('检查更新');
    await tester.scrollUntilVisible(
      tile,
      200,
      scrollable: find
          .descendant(
            of: find.byType(SettingsPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pump();
    await tester.tap(tile);
    await tester.pump();
  }

  testWidgets('更新检查期间行高与下方内容位置保持不变', (tester) async {
    final gate = Completer<void>();
    await pumpSettings(tester, service(gate: gate.future));
    final title = find.text('检查更新');
    final next = find.text('危险操作');
    final gap = tester.getTopLeft(next).dy - tester.getTopLeft(title).dy;
    await tapCheckUpdates(tester);
    expect(find.byType(forui.FCircularProgress), findsOneWidget);
    expect(find.bySemanticsLabel('正在检查更新'), findsOneWidget);
    expect(tester.getTopLeft(next).dy - tester.getTopLeft(title).dy, gap);
    gate.complete();
    await waitFor(tester, find.textContaining('还没有发布清单'), rounds: 100);
  });

  testWidgets('没有更新时说明已经是最新版本', (tester) async {
    await pumpSettings(
      tester,
      service(releases: [release(version: '0.1.1', build: 2)]),
    );
    await tapCheckUpdates(tester);
    await waitFor(tester, find.textContaining('已经是最新版本'), rounds: 100);
    expect(find.textContaining('已经是最新版本'), findsOneWidget);
  });

  testWidgets('清单为空时说明服务端还没有发布清单', (tester) async {
    await pumpSettings(tester, service());
    await tapCheckUpdates(tester);
    await waitFor(tester, find.textContaining('服务端还没有发布清单'), rounds: 100);
    expect(find.textContaining('服务端还没有发布清单'), findsOneWidget);
  });

  testWidgets('未同意用户须知时检查更新不发请求', (tester) async {
    var fetches = 0;
    final updates = UpdateCheckService(
      serverBaseUrl: () async => 'http://server.test',
      appVersion: '0.1.1-dev+2',
      releaseTrustJson: '测试信任清单',
      fetchReleases: (_) async {
        fetches++;
        return [release()];
      },
      verifySignature: ({required releaseTrustJson, required release}) async =>
          true,
    );
    await pumpSettings(tester, updates, networkAllowed: ValueNotifier(false));
    expect(find.text('同意用户须知之后才能检查更新'), findsOneWidget);

    await tapCheckUpdates(tester);
    await tester.pump(const Duration(milliseconds: 200));
    expect(fetches, 0);
    expect(find.text('有新版本可用'), findsNothing);
  });

  testWidgets('有更新时说明新版本并弹出提示', (tester) async {
    await pumpSettings(tester, service(releases: [release()]));
    await tapCheckUpdates(tester);
    await waitFor(tester, find.text('有新版本可用'), rounds: 100);

    // 提示里给出当前版本、新版本与更新说明，并给打开下载地址的按钮。
    expect(find.text('有新版本可用'), findsOneWidget);
    expect(find.textContaining('新版本 0.2.0'), findsWidgets);
    expect(find.text('登录、云端备份与同步'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '打开下载地址'), findsOneWidget);

    await tester.tap(find.text('以后再说'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('有新版本可用'), findsNothing);
    expect(find.textContaining('有新版本 0.2.0'), findsOneWidget);
  });

  testWidgets('低于最低版本时提示建议尽快更新，但不阻断使用', (tester) async {
    await pumpSettings(
      tester,
      service(releases: [release(minVersion: '0.2.0')]),
    );
    await tapCheckUpdates(tester);
    await waitFor(tester, find.text('建议尽快更新'), rounds: 100);

    // 文案说明云端功能可能不可用，同时保留“以后再说”，本机功能继续可用。
    expect(find.textContaining('云端同步与在线模型可能不可用'), findsOneWidget);
    expect(find.textContaining('请更新之后继续使用'), findsNothing);
    expect(find.text('以后再说'), findsOneWidget);

    await tester.tap(find.text('以后再说'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('建议尽快更新'), findsNothing);
  });

  testWidgets('网络失败时说明检查失败，没有更新提示', (tester) async {
    await pumpSettings(tester, service(failFetch: true));
    await tapCheckUpdates(tester);
    await waitFor(tester, find.textContaining('检查更新失败'), rounds: 100);
    expect(find.textContaining('无法连接服务端'), findsOneWidget);
    expect(find.text('有新版本可用'), findsNothing);
  });
}

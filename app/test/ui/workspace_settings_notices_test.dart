// 更新提示的出口与设置页的提示状态。
//
// 更新提示只在检查全部通过并且确实有更新时出现；提示本身不下载、不安装，用户
// 点“打开下载地址”才交给系统浏览器。设置页把每段操作的说明挂在触发它的卡片
// 下方，成功走短提示。这里分别核对提示的出口与提示状态的记录方式。

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/update_check_service.dart';
import 'package:zhixin/data/cloud/release_verification.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/platform/app_info.dart';
import 'package:zhixin/ui/features/settings_notices.dart';
import 'package:zhixin/ui/features/update_notice.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  late List<String> launchedUrls;
  bool launchResult = true;
  bool launchThrows = false;
  late _UpdateProbe probe;

  setUp(() {
    useFakeSecureStorage();
    launchedUrls = [];
    launchResult = true;
    launchThrows = false;
    probe = _UpdateProbe();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async {
        if (launchThrows) throw PlatformException(code: 'launch_failed');
        if (call.method == 'launch') {
          launchedUrls.add((call.arguments as Map)['url']! as String);
          return launchResult;
        }
        return null;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          null,
        );
  });

  Future<void> pumpLauncher(WidgetTester tester) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 1400),
      home: _UpdateLauncher(probe: probe),
    );
    await tester.pump();
  }

  Future<void> waitForUpdate(WidgetTester tester, String label) async {
    await waitFor(tester, find.text(label), rounds: 200);
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('启动检查发现有更新才弹提示，没有更新时保持静默', (tester) async {
    await pumpLauncher(tester);
    await tester.tap(find.text('启动检查（有更新）'));
    await waitForUpdate(tester, '有新版本可用');

    expect(find.text('当前版本 $appVersion，新版本 0.2.0（构建号 1）。'), findsOneWidget);
    expect(find.text('登录、云端备份与同步'), findsOneWidget);
    expect(find.text('可以按需要更新；不更新不影响本机记录。'), findsOneWidget);
    await tester.tap(find.text('以后再说'));
    await waitForGone(tester, find.text('有新版本可用'));

    await tester.tap(find.text('启动检查（清单为空）'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('有新版本可用'), findsNothing, reason: '启动检查没有更新时不打扰用户');
  });

  testWidgets('没有更新结论时提示直接返回，不弹任何对话框', (tester) async {
    await pumpLauncher(tester);
    await tester.tap(find.text('提示空结论'));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(Dialog), findsNothing);
    expect(find.textContaining('新版本'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点“打开下载地址”关掉提示，并把 https 地址交给系统浏览器', (tester) async {
    await pumpLauncher(tester);
    await tester.tap(find.text('提示 https 版本'));
    await waitForUpdate(tester, '有新版本可用');

    await tester.tap(find.widgetWithText(forui.FButton, '打开下载地址'));
    await waitForGone(tester, find.text('有新版本可用'));

    expect(launchedUrls, ['https://example.test/zhixin.apk']);
  });

  testWidgets('下载地址不是 https 时拒绝打开并说明原因', (tester) async {
    await pumpLauncher(tester);
    await tester.tap(find.text('打开 http 地址'));
    await waitFor(tester, find.text('下载地址不是 https，请先不要安装'));

    expect(launchedUrls, isEmpty, reason: '不是 https 的地址不交给浏览器');
    expect(probe.opened, isFalse);
  });

  testWidgets('浏览器打不开地址或打开报错时说明没有可用浏览器', (tester) async {
    await pumpLauncher(tester);
    launchResult = false;
    await tester.tap(find.text('打开正常地址'));
    await waitFor(tester, find.text('没有可以打开下载地址的浏览器'));
    expect(probe.opened, isFalse);

    await clearToasts(tester);
    launchThrows = true;
    await tester.tap(find.text('打开正常地址'));
    await waitFor(tester, find.text('没有可以打开下载地址的浏览器'));
    expect(probe.opened, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置页的失败说明挂在对应的一段，成功只给短提示', (tester) async {
    final notices = SettingsNotices();
    addTearDown(notices.dispose);
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 900),
      home: _NoticesHost(notices: notices),
    );
    await tester.pump();

    await tester.tap(find.text('写入成功'));
    await waitFor(tester, find.text('已保存外观'));
    expect(find.text('已保存外观'), findsOneWidget, reason: '成功走短提示');
    expect(notices.has(SettingsArea.appearance), isFalse);

    await tester.tap(find.text('写入失败'));
    await waitFor(tester, find.text('外观没有保存'));
    expect(notices.has(SettingsArea.appearance), isTrue);
    expect(
      find.textContaining('外观没有保存'),
      findsOneWidget,
      reason: '失败说明留在这一段卡片下方',
    );
  });

  test('设置页提示只记下最后一条说明，重复清除与重复加载失败不再通知', () {
    final notices = SettingsNotices();
    addTearDown(notices.dispose);
    var changes = 0;
    notices.addListener(() => changes++);

    expect(notices.has(SettingsArea.updates), isFalse);
    notices.report(SettingsArea.updates, '检查更新失败');
    expect(notices.has(SettingsArea.updates), isTrue);
    expect(changes, 1);

    notices.clear(SettingsArea.updates);
    expect(notices.has(SettingsArea.updates), isFalse);
    expect(changes, 2);
    notices.clear(SettingsArea.updates);
    expect(changes, 2, reason: '本来就没有说明时不通知');

    notices.setLoadFailure('读取设置项失败');
    expect(notices.loadFailure, '读取设置项失败');
    expect(changes, 3);
    notices.setLoadFailure('读取设置项失败');
    expect(changes, 3, reason: '同一句加载失败不重复通知');
    notices.clearLoadFailure();
    expect(notices.loadFailure, isNull);
    expect(changes, 4);
    notices.clearLoadFailure();
    expect(changes, 4);
  });
}

/// 一次提示调用的结论：打开地址与否。
class _UpdateProbe {
  bool? opened;
}

/// 从按钮上进入各个提示出口，结果写进 [_UpdateProbe]。
class _UpdateLauncher extends StatelessWidget {
  const _UpdateLauncher({required this.probe});

  final _UpdateProbe probe;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        forui.FButton(
          onPress: () => showStartupUpdateCheck(
            context,
            UpdateCheckService(
              serverBaseUrl: () async => 'http://server.test',
              appVersion: '0.1.1-dev+2',
              publicKeyPem: '内置公钥',
              fetchReleases: (_) async => [_releaseForTest()],
              verifySignature: ({
                required publicKeyPem,
                required releaseTrustJson,
                required release,
              }) async => true,
            ),
          ),
          child: const Text('启动检查（有更新）'),
        ),
        forui.FButton(
          onPress: () => showStartupUpdateCheck(
            context,
            UpdateCheckService(
              serverBaseUrl: () async => 'http://server.test',
              appVersion: '0.1.1-dev+2',
              publicKeyPem: '内置公钥',
              fetchReleases: (_) async => const [],
              verifySignature: ({
                required publicKeyPem,
                required releaseTrustJson,
                required release,
              }) async => true,
            ),
          ),
          child: const Text('启动检查（清单为空）'),
        ),
        forui.FButton(
          onPress: () =>
              showUpdateNotice(context, const UpdateCheckResult.upToDate()),
          child: const Text('提示空结论'),
        ),
        forui.FButton(
          onPress: () => showUpdateNotice(
            context,
            UpdateCheckResult.updateAvailable(
              _releaseForTest(),
              belowMinimum: false,
            ),
          ),
          child: const Text('提示 https 版本'),
        ),
        forui.FButton(
          onPress: () async {
            probe.opened = await openReleaseDownload(
              context,
              _releaseForTest(url: 'http://example.test/zhixin.apk'),
            );
          },
          child: const Text('打开 http 地址'),
        ),
        forui.FButton(
          onPress: () async {
            probe.opened = await openReleaseDownload(
              context,
              _releaseForTest(),
            );
          },
          child: const Text('打开正常地址'),
        ),
      ],
    ),
  );
}

/// 用例里的一份发布清单项；只改地址，其余字段保持能过检查的形状。
ServerRelease _releaseForTest({
  String url = 'https://example.test/zhixin.apk',
}) => ServerRelease(
  platform: 'android',
  version: '0.2.0',
  build: 1,
  url: url,
  sha256: releaseSha256Hex(utf8.encode('zhixin apk bytes')),
  signature: 'c2lnbmF0dXJl',
  minVersion: '0.1.0',
  notes: '登录、云端备份与同步',
);

/// 设置页提示的宿主：两个操作分别走成功与失败，失败说明按段挂在按钮下方。
class _NoticesHost extends StatelessWidget {
  const _NoticesHost({required this.notices});

  final SettingsNotices notices;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: notices,
    builder: (context, _) => Scaffold(
      body: Column(
        children: [
          forui.FButton(
            onPress: () =>
                notices.reportResult(context, SettingsArea.appearance, '已保存外观'),
            child: const Text('写入成功'),
          ),
          forui.FButton(
            onPress: () => notices.reportResult(
              context,
              SettingsArea.appearance,
              '外观没有保存',
              failed: true,
            ),
            child: const Text('写入失败'),
          ),
          ?notices.resultFor(context, SettingsArea.appearance),
        ],
      ),
    ),
  );
}

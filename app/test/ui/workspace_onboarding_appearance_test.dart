// 引导页外观这一步写入失败时的说法，以及登录页底部两份文件的入口：写盘失败
// 留在这一步说明，选中态退回控制器当前的值；两份文件从引导页点开走应用内的
// 文档页，读不到服务端正文时回退随包内置的那一份。

import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/platform/onboarding_store.dart';
import 'package:zhixin/platform/theme_preference_store.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';
import 'package:zhixin/ui/design/zhixin_segmented.dart';
import 'package:zhixin/ui/features/legal_document.dart';
import 'package:zhixin/ui/features/onboarding_page.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';

import '../support/fake_server.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests(disableTelemetry: false);

  late FakeServer server;

  setUp(() {
    server = FakeServer();
    FlutterSecureStorage.setMockInitialValues({});
  });

  /// 等界面出现某个东西：真实等待让文件与网络完成，假时间让界面重建。
  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 400,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  /// 装上真实的引导装配：首次启动走登录与外观两步，服务端换成假服务端。
  Future<void> openApp(
    WidgetTester tester, {
    ThemePreferenceController<ThemeMode>? themeMode,
    ThemePreferenceController<ZhixinAccent>? themeAccent,
  }) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ZhixinApp(
          onboardingStore: OnboardingStore(directory.path),
          themeMode: themeMode,
          themeAccent: themeAccent,
          serverClientFactory: (base) =>
              ServerClient(baseUrl: base, httpClient: server.client),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await pumpUntil(tester, find.byType(OnboardingPage));
  }

  /// 进入应用时先弹同意对话框：勾选之后同意，才能到登录表单。
  Future<void> agreeInConsent(WidgetTester tester) async {
    await pumpUntil(tester, find.text('本人已阅读并同意《用户须知》与《隐私政策》'));
    await tester.tap(find.text('本人已阅读并同意《用户须知》与《隐私政策》'));
    await tester.pump();
    await tester.tap(find.widgetWithText(forui.FButton, '同意并继续'));
    await pumpUntil(tester, find.text('先在本机用'));
    await tester.pumpAndSettle();
  }

  testWidgets('外观写盘失败时留在这一步说明，选中态退回原来的值', (tester) async {
    // 偏好文件写在一个被同名普通文件占住的目录里：写盘会以文件系统错误失败。
    final blockedMode = File('${directory.path}/blocked-mode');
    final blockedAccent = File('${directory.path}/blocked-accent');
    await tester.runAsync(() async {
      await blockedMode.writeAsString('占位');
      await blockedAccent.writeAsString('占位');
    });
    final themeMode = ThemePreferenceController.mode(
      store: ThemePreferenceStore.mode(blockedMode.path),
    );
    final themeAccent = ThemePreferenceController.accent(
      store: ThemePreferenceStore.accent(blockedAccent.path),
    );
    addTearDown(themeMode.dispose);
    addTearDown(themeAccent.dispose);

    await openApp(tester, themeMode: themeMode, themeAccent: themeAccent);
    await agreeInConsent(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '先在本机用'));
    await pumpUntil(tester, find.text('选择外观'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('深色'));
    await pumpUntil(tester, find.textContaining('保存外观没有完成'), rounds: 200);
    expect(find.textContaining('当前外观没有改动'), findsOneWidget);
    expect(find.textContaining('可以重新选择一次'), findsOneWidget);
    expect(
      tester
          .widget<ZhixinSegmented<ThemeMode>>(
            find.byType(ZhixinSegmented<ThemeMode>),
          )
          .selected,
      ThemeMode.system,
      reason: '写盘失败之后选中态回到控制器当前的值',
    );
    expect(themeMode.value, ThemeMode.system, reason: '外观没有改动');

    await tester.tap(find.bySemanticsLabel('苔绿主题色'));
    await pumpUntil(tester, find.textContaining('保存主题色没有完成'), rounds: 200);
    expect(find.textContaining('当前主题色没有改动'), findsOneWidget);
    expect(themeAccent.value, kDefaultAccent, reason: '主题色没有改动');
    expect(tester.takeException(), isNull);
  });

  testWidgets('引导登录页底部可以打开用户须知与隐私政策', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);

    // 两份文件在登录表单底部：滚到能看见之后再点。
    final terms = find.text('《用户须知》');
    await tester.scrollUntilVisible(
      terms,
      200,
      scrollable: find
          .descendant(
            of: find.byType(OnboardingPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(terms);
    await tester.pumpAndSettle();
    expect(find.byType(LegalDocumentPage), findsOneWidget);
    await pumpUntil(tester, find.byType(MarkdownText), rounds: 200);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingPage), findsOneWidget, reason: '关掉文档回到登录页');

    final privacy = find.text('《隐私政策》');
    await tester.scrollUntilVisible(
      privacy,
      200,
      scrollable: find
          .descendant(
            of: find.byType(OnboardingPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(privacy);
    await tester.pumpAndSettle();
    expect(find.byType(LegalDocumentPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

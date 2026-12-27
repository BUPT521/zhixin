import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/update_check_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/telemetry_store.dart';
import 'package:zhixin/platform/app_paths.dart';
import 'package:zhixin/platform/onboarding_store.dart';
import 'package:zhixin/ui/features/home_shell.dart';
import 'package:zhixin/ui/features/legal_document.dart';
import 'package:zhixin/ui/features/legal_links.dart';
import 'package:zhixin/ui/features/onboarding_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';
import 'package:zhixin/ui/design/zhixin_toast.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';
import 'package:zhixin/ui/design/zhixin_segmented.dart';
import 'package:zhixin/platform/theme_preference_store.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart' show ZhixinMark;

import '../support/fake_server.dart';
import '../support/telemetry.dart';
import 'workspace_support.dart';

/// 首次启动引导的两步流程：登录页作首屏、进入时的同意对话框、退出应用、
/// 外观、版本升级。
void main() {
  registerWorkspaceTests(disableTelemetry: false);

  late FakeServer server;
  late Map<String, String> secrets;
  late int updateChecks;

  setUp(() async {
    server = FakeServer();
    secrets = {};
    updateChecks = 0;
    FlutterSecureStorage.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final args = (call.arguments as Map?)?.cast<String, Object?>() ?? {};
        final key = args['key'] as String?;
        switch (call.method) {
          case 'write':
            secrets[key!] = args['value']! as String;
            return null;
          case 'read':
            return secrets[key];
          case 'delete':
            secrets.remove(key);
            return null;
          case 'containsKey':
            return secrets.containsKey(key);
          case 'readAll':
            return secrets;
          case 'deleteAll':
            secrets.clear();
            return null;
        }
        return null;
      },
    );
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

  Future<void> settle(WidgetTester tester, {int rounds = 20}) async {
    for (var round = 0; round < rounds; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 等换空间之后新建的应用根打开数据库。
  ///
  /// 这个应用根是在测试的假异步区里建起来的，直接从 `runAsync` 里等它的 `ready`
  /// 会跨区等待而卡住；这里按帧推进，让它自己的异步继续走完。
  Future<void> waitReady(WidgetTester tester, AppScopeState state) async {
    var done = false;
    Object? failure;
    state.ready.then(
      (_) => done = true,
      onError: (Object error, StackTrace _) {
        failure = error;
        done = true;
      },
    );
    for (var round = 0; round < 600 && !done; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(failure, isNull);
    expect(done, isTrue, reason: '换空间之后的应用根没有在时限内打开');
  }

  Future<void> openApp(
    WidgetTester tester, {
    OnboardingRecord record = const OnboardingRecord(),
    bool signedIn = false,
    AppSpaces? spaces,
    String spaceId = AppSpaces.local,
    ThemePreferenceController<ZhixinAccent>? themeAccent,
    ThemePreferenceController<ThemeMode>? themeMode,
    OnboardingStore? onboardingStore,
    Size size = const Size(390, 1400),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ZhixinApp(
          onboardingStore: onboardingStore ?? OnboardingStore(directory.path),
          onboardingRecord: record,
          signedIn: signedIn,
          spaces: spaces,
          spaceId: spaceId,
          themeAccent: themeAccent,
          themeMode: themeMode,
          updates: countingUpdates(),
          serverClientFactory: (base) =>
              ServerClient(baseUrl: base, httpClient: server.client),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await pumpUntil(
      tester,
      find.byWidgetPredicate(
        (widget) => widget is OnboardingPage || widget is HomeShell,
      ),
    );
  }

  /// 填好登录表单；[register] 为真时先切到注册形态，填确认密码，再走注册的第一步：
  /// 点“获取验证码”，把假服务端记下的六位验证码填进验证码输入框。
  Future<void> enterCredentials(
    WidgetTester tester, {
    required String email,
    String password = 'password123',
    bool register = false,
  }) async {
    if (register) {
      await tester.tap(find.text('还没有账号？注册'));
      await settle(tester);
    }
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(0), email);
    if (register) {
      // 注册形态里的输入框依次是邮箱、验证码、密码、确认密码；验证码输入框
      // 一直显示，“获取验证码”在它下面。
      await tester.enterText(fields.at(2), password);
      await tester.enterText(fields.at(3), password);
      await tester.pump();
      await tester.tap(find.widgetWithText(forui.FButton, '获取验证码'));
      await pumpUntil(tester, find.textContaining('请查收'));
      await tester.enterText(
        find.byType(EditableText).at(1),
        server.codeFor(email, 'register')!,
      );
    } else {
      await tester.enterText(fields.at(1), password);
    }
    await tester.pump();
  }

  /// 等进入应用时弹出的同意对话框出现，勾选之后点“同意并继续”。
  Future<void> agreeInConsent(WidgetTester tester) async {
    await pumpUntil(tester, find.text('本人已阅读并同意《用户须知》与《隐私政策》'));
    await tester.tap(find.text('本人已阅读并同意《用户须知》与《隐私政策》'));
    await tester.pump();
    await tester.tap(find.widgetWithText(forui.FButton, '同意并继续'));
    await settle(tester);
  }

  /// 点“暂时退出”：这次不写状态，只向平台要一次结束应用。
  Future<void> exitInConsent(WidgetTester tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await pumpUntil(tester, find.text('用户须知与隐私政策'));
    await tester.tap(find.widgetWithText(forui.FButton, '暂时退出'));
    await settle(tester);
    expect(calls, contains('SystemNavigator.pop'), reason: '暂时退出结束应用');
  }

  /// 等隐私上报的首次说明状态写完；同意之后它跟文件写入一起完成。
  Future<void> waitForTelemetry(
    WidgetTester tester, {
    required bool enabled,
  }) async {
    var seen = false;
    for (var round = 0; round < 200 && !seen; round++) {
      await tester.runAsync(() async {
        seen = await TelemetryStore(filesDir: directory.path).noticeSeen();
        if (!seen) await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(seen, isTrue, reason: '同意之后没有写下隐私上报的说明状态');
    await tester.runAsync(() async {
      expect(await TelemetryStore(filesDir: directory.path).enabled(), enabled);
    });
  }

  /// 在假服务端先建好一个账号，用例用“登录”而不是“注册”走登录页。
  Future<void> seedAccountOnServer(String email) async {
    await server.client.post(
      Uri.parse('http://server.test/v1/auth/register'),
      headers: const {'content-type': 'application/json'},
      body: jsonEncode({
        'identifier': email,
        'password': 'password123',
        'code': '123456',
        'device_name': 'seed',
      }),
    );
  }

  testWidgets('进入应用就在登录页上弹同意对话框', (tester) async {
    await openApp(tester);
    expect(find.text('登录'), findsWidgets);
    expect(find.byKey(const ValueKey('onboarding-step-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-step-1')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('onboarding-step-2')),
      findsNothing,
      reason: '同意不占一步，进度点只有两段',
    );

    await pumpUntil(tester, find.text('用户须知与隐私政策'));
    expect(server.loginRequests, 0, reason: '同意之前不发登录请求');
    expect(
      tester
          .widget<forui.FButton>(find.widgetWithText(forui.FButton, '同意并继续'))
          .onPress,
      isNull,
      reason: '没有勾选就不同意',
    );

    await tester.tap(find.text('本人已阅读并同意《用户须知》与《隐私政策》'));
    await tester.pump();
    expect(
      tester
          .widget<forui.FButton>(find.widgetWithText(forui.FButton, '同意并继续'))
          .onPress,
      isNotNull,
    );
    // 按下的反馈与选中动画要走完，别把计时器留给用例收尾检查。
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('点外面与返回键都关不掉同意对话框', (tester) async {
    await openApp(tester);
    await pumpUntil(tester, find.text('用户须知与隐私政策'));

    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    expect(find.text('用户须知与隐私政策'), findsOneWidget, reason: '点外面不关');

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('用户须知与隐私政策'), findsOneWidget, reason: '返回键也不关');
    expect(
      find.widgetWithText(forui.FButton, '暂时退出'),
      findsOneWidget,
      reason: '另一个出口是暂时退出',
    );

    await tester.runAsync(() async {
      final record = await OnboardingStore(directory.path).read();
      expect(record.termsVersion, 0, reason: '没有回答就不写状态');
      expect(record.completed, isFalse);
    });
  });

  testWidgets('暂时退出结束应用，这次不写同意也不写拒绝', (tester) async {
    await openApp(tester);
    await exitInConsent(tester);

    expect(server.actives, isEmpty, reason: '退出之前不上报匿名活跃');
    expect(updateChecks, 0, reason: '退出之前不检查更新');
    await tester.runAsync(() async {
      final record = await OnboardingStore(directory.path).read();
      expect(record.completed, isFalse);
      expect(record.agreed, isFalse);
      expect(record.termsVersion, 0, reason: '下次启动重新询问');
      expect(
        await TelemetryStore(filesDir: directory.path).noticeSeen(),
        isFalse,
        reason: '退出之前不写匿名统计的首次说明状态',
      );
    });
  });

  testWidgets('先在本机用直接到外观，返回回到登录页', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);

    await tester.tap(find.widgetWithText(forui.FButton, '先在本机用'));
    await pumpUntil(tester, find.text('选择外观'));
    await tester.runAsync(() async {
      final record = await OnboardingStore(directory.path).read();
      expect(record.stage, OnboardingStage.appearance);
      expect(record.agreed, isTrue, reason: '先在本机用只是这次不登录，同意状态不动');
      expect(record.termsVersion, kTermsVersion);
    });

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('登录'), findsWidgets);
  });

  testWidgets('底部上一步回到登录页，主操作仍然一步一页', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);
    expect(find.text('登录'), findsWidgets);

    await tester.tap(find.widgetWithText(forui.FButton, '先在本机用'));
    await pumpUntil(tester, find.text('选择外观'));
    expect(find.widgetWithText(forui.FButton, '上一步'), findsOneWidget);
    expect(
      find.widgetWithText(forui.FButton, '跳过'),
      findsNothing,
      reason: '外观这一步只有完成，不改外观直接点完成',
    );
    expect(find.widgetWithText(forui.FButton, '完成'), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '上一步'));
    await settle(tester);
    expect(find.text('登录'), findsWidgets, reason: '上一步回到登录页');

    await tester.tap(find.widgetWithText(forui.FButton, '先在本机用'));
    await pumpUntil(tester, find.text('选择外观'));
    expect(find.text('选择外观'), findsOneWidget);
  });

  testWidgets('左右划动与底栏同一套整页滑动', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);

    /// 在步骤内容的上缘开始一次横拖：那里只有标题或标记，不和表单抢手势。
    Future<TestGesture> startSwipe({double x = 60}) async {
      final topLeft = tester.getTopLeft(find.byType(TabSlideStack));
      return tester.startGesture(topLeft + Offset(x, 60));
    }

    // 登录页往前划与“先在本机用”相同：松手翻到外观。
    final loginDx = tester.getTopLeft(find.text('登录').first).dx;
    final forward = await startSwipe(x: 320);
    await forward.moveBy(const Offset(-60, 0));
    await forward.moveBy(const Offset(-60, 0));
    await tester.pump();
    expect(
      tester.getTopLeft(find.text('登录').first).dx,
      lessThan(loginDx - 30),
      reason: '拖动途中当前这一步跟着手指走',
    );
    await forward.moveBy(const Offset(-150, 0));
    await forward.up();
    await pumpUntil(tester, find.text('选择外观'));
    await settle(tester);
    expect(find.text('选择外观'), findsOneWidget, reason: '左划进入外观');

    // 右划回到登录页；落位停稳之后再往回划。
    final appearanceDx = tester.getTopLeft(find.text('选择外观')).dx;
    final back = await startSwipe();
    await back.moveBy(const Offset(60, 0));
    await back.moveBy(const Offset(60, 0));
    await tester.pump();
    expect(
      tester.getTopLeft(find.text('选择外观')).dx,
      greaterThan(appearanceDx + 30),
      reason: '右划时外观这一步跟着手指往右走',
    );
    await back.moveBy(const Offset(120, 0));
    await back.up();
    await pumpUntil(tester, find.text('登录'));
    await settle(tester);
    expect(find.text('登录'), findsWidgets, reason: '右划回到登录页');
  });

  testWidgets('点步骤点可以直接到外观，也可以点回来', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);

    await tester.tap(find.byKey(const ValueKey('onboarding-step-1')));
    await pumpUntil(tester, find.text('选择外观'));
    await tester.runAsync(() async {
      expect(
        (await OnboardingStore(directory.path).read()).stage,
        OnboardingStage.appearance,
        reason: '点进度点往前跳也先写盘',
      );
    });

    await tester.tap(find.byKey(const ValueKey('onboarding-step-0')));
    await settle(tester);
    expect(find.text('登录'), findsWidgets, reason: '点回来');
  });

  testWidgets('键盘弹出时底栏留在屏幕底边，滚动区在键盘上方结束', (tester) async {
    // 真机上手势条占掉一段底部安全区；键盘弹起时这一段在 padding 里被键盘吃掉
    // 归零，viewPadding 不变，底栏的位置只能按 viewPadding 算。
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    tester.view.padding = const FakeViewPadding(bottom: 34);
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);

    await openApp(tester);
    await agreeInConsent(tester);

    // “先在本机用”在底栏右侧，底栏有没有跟着键盘动看它的位置。
    final button = find.widgetWithText(
      forui.FButton,
      '先在本机用',
      skipOffstage: false,
    );
    final before = tester.getRect(button);
    expect(find.semantics.byLabel('先在本机用'), findsOne);
    // 键盘收起时滚动区在底栏上方结束；键盘弹出之后它到键盘上沿为止。
    final pageBefore = tester.getRect(find.byType(ListView));

    tester.view.viewInsets = const FakeViewPadding(bottom: 400);
    tester.view.padding = FakeViewPadding.zero;
    addTearDown(tester.view.resetViewInsets);
    // 跟手：让位用当帧的键盘高度，不隔一次落位。
    await tester.pump();
    expect(
      tester.getRect(find.byType(ListView)).bottom,
      closeTo(1400 - 400, 0.5),
      reason: '键盘让位与键盘同一帧，内容区当帧就跟着收',
    );

    await settle(tester);

    expect(tester.getRect(button), before, reason: '底栏贴着屏幕底边，键盘弹出时不上移，由键盘把它盖住');
    expect(find.semantics.byLabel('先在本机用'), findsNothing);
    await tester.tapAt(before.center);
    await settle(tester);
    expect(find.text('选择外观'), findsNothing, reason: '遮住的按钮不接收点击');
    expect(
      tester.getRect(find.byType(ListView)).bottom,
      closeTo(1400 - 400, 0.5),
      reason: '滚动区到键盘上沿为止，页面顶部不跟着键盘上移，键盘上方也不多留一段空白',
    );
    expect(
      pageBefore.bottom,
      greaterThan(1400 - 400),
      reason: '键盘收起时滚动区一直到底栏上沿，键盘弹出后这一段由键盘接走',
    );

    // 键盘盖住下半页时，表单仍然滚得到底，主按钮停在键盘上面。
    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await settle(tester);
    expect(
      tester.getRect(find.widgetWithText(forui.FButton, '登录')).bottom,
      lessThanOrEqualTo(1400 - 400),
      reason: '键盘弹出时登录按钮可以滚到键盘上面',
    );
  });

  testWidgets('键盘消失时内容区跟着回到原高度', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);
    final before = tester.getRect(find.byType(ListView));

    tester.view.viewInsets = const FakeViewPadding(bottom: 400);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await settle(tester);

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(find.semantics.byLabel('先在本机用'), findsOne);
    expect(
      tester.getRect(find.byType(ListView)).bottom,
      closeTo(before.bottom, 0.5),
      reason: '键盘收起时内容区同一帧回到底栏上沿',
    );
  });

  for (final (size, scale, top) in const [
    (Size(360, 800), 1.0, 0.0),
    (Size(360, 800), 1.0, 68.0),
    (Size(320, 620), 1.5, 0.0),
    (Size(800, 360), 1.5, 0.0),
  ]) {
    testWidgets('注册表单的协议链接与底部操作区分开显示，$size 字号 $scale 顶部安全区 $top', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final safe = FakeViewPadding(top: top, bottom: 24);
      tester.view.viewPadding = safe;
      tester.view.padding = safe;
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetPadding);
      await openApp(
        tester,
        record: const OnboardingRecord(
          agreed: true,
          termsVersion: kTermsVersion,
        ),
        size: size,
      );
      final register = find.text('还没有账号？注册');
      await tester.ensureVisible(register);
      await tester.pump();
      await tester.tap(register);
      await settle(tester);
      final bar = tester.getRect(find.widgetWithText(forui.FButton, '先在本机用'));
      final list = tester.getRect(find.byType(ListView));
      expect(
        list.bottom,
        lessThanOrEqualTo(bar.top),
        reason: '表单在任何滚动位置都不能从按钮背后经过',
      );
      final links = find.byType(LegalInlineLinks);
      final scroll = Scrollable.of(tester.element(links)).position;
      if (size == const Size(360, 800)) {
        expect(scroll.maxScrollExtent, 0, reason: '普通屏进入注册时应直接看完整页和两份协议');
        expect(
          tester.getRect(find.byType(ZhixinMark)).top,
          greaterThanOrEqualTo(list.top),
        );
        expect(tester.getRect(links).bottom, lessThanOrEqualTo(list.bottom));
        expect(find.text('《用户须知》').hitTestable(), findsOneWidget);
        expect(find.text('《隐私政策》').hitTestable(), findsOneWidget);
        for (final link in tester.elementList(find.byType(LegalTextLink))) {
          expect(link.size!.height, greaterThanOrEqualTo(44));
        }
      }
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pump();
      expect(tester.getRect(links).bottom, lessThanOrEqualTo(bar.top));
      expect(find.text('《隐私政策》').hitTestable(), findsOneWidget);
      expect(find.text('已经有账号？返回登录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final register in [true, false]) {
    testWidgets('${register ? '注册' : '登录'}收起键盘后连续查看两份协议，返回不重新唤起键盘', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const safe = FakeViewPadding(top: 52, bottom: 24);
      addTearDown(tester.view.resetViewInsets);
      tester.view.viewPadding = safe;
      tester.view.padding = safe;
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetPadding);
      await openApp(
        tester,
        record: const OnboardingRecord(
          agreed: true,
          termsVersion: kTermsVersion,
        ),
        size: const Size(320, 620),
      );
      if (register) {
        final link = find.text('还没有账号？注册');
        await tester.ensureVisible(link);
        await tester.pump();
        await tester.tap(link);
        await settle(tester);
      }

      // 模拟安卓系统返回键：软键盘已经收起，密码或确认密码仍有焦点。
      final field = editableFields().last;
      await tester.ensureVisible(field);
      await tester.pump();
      await tester.enterText(field, 'example123');
      tester.view.padding = const FakeViewPadding(top: 52);
      tester.view.viewInsets = const FakeViewPadding(bottom: 283);
      await settle(tester);
      tester.testTextInput.hide();
      tester.view.resetViewInsets();
      tester.view.padding = safe;
      await settle(tester);
      final links = find.byType(LegalInlineLinks);
      final position = Scrollable.of(tester.element(links)).position;
      position.jumpTo(position.maxScrollExtent);
      await settle(tester);
      final before = tester.getRect(links);
      final editor = tester.widget<EditableText>(field);
      expect(editor.focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isFalse);
      final logged = tester.testTextInput.log.length;

      final order = register ? ['《用户须知》', '《隐私政策》'] : ['《隐私政策》', '《用户须知》'];
      for (final label in order) {
        expect(find.text(label).hitTestable(), findsOneWidget);
        await tester.tap(find.text(label));
        await pumpUntil(tester, find.byType(LegalDocumentPage));
        await settle(tester);
        await tester.binding.handlePopRoute();
        await settle(tester, rounds: 30);
        expect(tester.getRect(links), before);
        expect(
          tester.widget<EditableText>(field).controller.text,
          'example123',
        );
        expect(tester.widget<EditableText>(field).focusNode.hasFocus, isFalse);
        expect(tester.testTextInput.isVisible, isFalse);
      }
      expect(
        tester.testTextInput.log
            .skip(logged)
            .where((call) => call.method == 'TextInput.show'),
        isEmpty,
      );
      await tester.ensureVisible(field);
      await tester.pump();
      await tester.tap(field);
      await tester.pump();
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('同意对话框里打开隐私开关，同意的值写进首次说明状态', (tester) async {
    await openApp(tester);
    await pumpUntil(tester, find.text('用户须知与隐私政策'));

    // 打开匿名使用统计与崩溃报告，再看这个值有没有随同意一起写下去。
    await tester.tap(find.text('匿名使用统计与崩溃报告'));
    await tester.pump();
    await tester.tap(find.text('本人已阅读并同意《用户须知》与《隐私政策》'));
    await tester.pump();
    expect(
      tester
          .widget<forui.FButton>(find.widgetWithText(forui.FButton, '同意并继续'))
          .onPress,
      isNotNull,
      reason: '勾选之后才能同意',
    );
    await tester.tap(find.widgetWithText(forui.FButton, '同意并继续'));
    await settle(tester);
    expect(find.text('用户须知与隐私政策'), findsNothing, reason: '同意之后对话框关闭');

    await waitForTelemetry(tester, enabled: true);
    expect(server.actives, isEmpty, reason: '引导里同意时不发这次上报');
    expect(server.loginRequests, 0, reason: '同意不等于登录');
  });

  testWidgets('须知版本升级时在首页补同意', (tester) async {
    await openApp(
      tester,
      record: OnboardingRecord(
        completed: true,
        termsVersion: kTermsVersion - 1,
        agreed: true,
      ),
    );
    await pumpUntil(tester, find.byType(HomeShell));
    await pumpUntil(tester, find.text('用户须知与隐私政策已更新'));
    expect(find.byType(OnboardingPage), findsNothing);

    await tester.tap(find.text('本人已阅读并同意《用户须知》与《隐私政策》'));
    await tester.pump();
    await tester.tap(find.widgetWithText(forui.FButton, '同意并继续'));
    await settle(tester);
    await tester.runAsync(() async {
      final record = await OnboardingStore(directory.path).read();
      expect(record.termsVersion, kTermsVersion);
      expect(record.agreed, isTrue);
    });
  });

  testWidgets('完成之后再次启动直接进入首页', (tester) async {
    await tester.runAsync(() => disableTelemetryForTests(directory.path));
    await openApp(
      tester,
      record: const OnboardingRecord(
        completed: true,
        termsVersion: kTermsVersion,
        agreed: true,
      ),
    );
    expect(find.byType(HomeShell), findsOneWidget);
    expect(find.byType(OnboardingPage), findsNothing);
  });

  testWidgets('登录成功之后子树重建仍停在外观，此前选的外观保留', (tester) async {
    final spaces = AppSpaces(
      AppPaths(directory.path, cacheDir: directory.path),
    );
    final localDir = spaces.pathsFor(AppSpaces.local).filesDir;
    final themeAccent = ThemePreferenceController.accent(
      store: ThemePreferenceStore.accent(localDir),
    );
    final themeMode = ThemePreferenceController.mode(
      store: ThemePreferenceStore.mode(localDir),
    );
    addTearDown(themeAccent.dispose);
    addTearDown(themeMode.dispose);
    await openApp(
      tester,
      spaces: spaces,
      themeAccent: themeAccent,
      themeMode: themeMode,
    );
    await agreeInConsent(tester);

    // 先到外观选一个主题色，再返回登录，验证换空间之后这一步与外观都还在。
    await tester.tap(find.widgetWithText(forui.FButton, '先在本机用'));
    await pumpUntil(tester, find.text('选择外观'));
    // 新页是淡入的，语义树等动画走完才完整；按读屏名称点色块前先等一帧。
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('苔绿主题色'));
    await settle(tester);
    // 换主题色要先写完文件再改值，负载高时一次 settle 可能还没走到重建。
    await pumpUntilCondition(
      tester,
      () =>
          Theme.of(tester.element(find.byType(OnboardingPage)))
              .colorScheme
              .primary ==
          ZhixinAccent.moss.light,
      reason: '点选的苔绿主题色没有生效',
    );

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('登录'), findsWidgets);

    await enterCredentials(
      tester,
      email: 'onboarding@example.com',
      register: true,
    );
    await tester.tap(find.widgetWithText(forui.FButton, '注册'));
    await pumpUntil(tester, find.text('选择外观'));

    // 换空间之后的新应用根还在开库，收尾前等它就绪，tearDown 才能关干净。
    scope = tester.state<AppScopeState>(find.byType(AppScope));
    await waitReady(tester, scope!);

    expect(scope!.spaceId, isNot(AppSpaces.local), reason: '第一次登录换成账号空间');
    expect(find.byType(HomeShell), findsNothing, reason: '引导还没走完');
    // 新应用根装的控制器从换过来的目录里读外观，文件读完才换值；等到颜色
    // 真正生效再断言，避免负载高时在读完文件之前下结论。
    await pumpUntilCondition(
      tester,
      () =>
          Theme.of(tester.element(find.byType(OnboardingPage)))
              .colorScheme
              .primary ==
          ZhixinAccent.moss.light,
      reason: '换空间之后此前选的外观没有生效',
    );
    await tester.runAsync(() async {
      expect(
        (await OnboardingStore(directory.path).read()).stage,
        OnboardingStage.appearance,
      );
    });
  });

  /// 在假服务端建好账号并从引导登录，自动进入外观之后再返回已登录的样子。
  Future<void> signInFromOnboarding(WidgetTester tester, String email) async {
    final spaces = AppSpaces(
      AppPaths(directory.path, cacheDir: directory.path),
    );
    await tester.runAsync(() => seedAccountOnServer(email));
    await openApp(tester, spaces: spaces);
    await agreeInConsent(tester);
    await enterCredentials(tester, email: email);
    await tester.tap(find.widgetWithText(forui.FButton, '登录'));
    await pumpUntil(tester, find.text('选择外观'));
    // 换空间之后的新应用根还在开库，收尾前等它就绪，tearDown 才能关干净。
    scope = tester.state<AppScopeState>(find.byType(AppScope));
    await waitReady(tester, scope!);
    await settle(tester);
    expect(find.text('选择外观'), findsOneWidget, reason: '登录成功自动进入外观');
    expect(find.text('账号已登录'), findsNothing);
    await tester.tap(find.widgetWithText(forui.FButton, '上一步'));
    await pumpUntil(tester, find.text(email));
    await settle(tester);
  }

  testWidgets('登录之后自动进入外观，返回登录页是已登录的样子', (tester) async {
    const email = 'login-onboarding@example.com';
    await signInFromOnboarding(tester, email);

    expect(find.widgetWithText(forui.FButton, '登录'), findsNothing);
    expect(find.byType(EditableText), findsNothing, reason: '已登录时不再显示表单');
    expect(find.widgetWithText(forui.FButton, '先在本机用'), findsNothing);
    expect(find.text('重新登录'), findsNothing);
    expect(find.widgetWithText(forui.FButton, '退出'), findsOneWidget);
    expect(find.text('添加账号'), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '继续'));
    await pumpUntil(tester, find.text('选择外观'));
    await settle(tester);
    expect(find.text('账号已登录'), findsNothing, reason: '外观页不再重复登录状态');
    await tester.runAsync(() async {
      final record = await OnboardingStore(directory.path).read();
      expect(record.stage, OnboardingStage.appearance);
      expect(record.agreed, isTrue);
      expect(record.completed, isFalse, reason: '还要走完外观这一步');
    });

    await tester.tap(find.widgetWithText(forui.FButton, '上一步'));
    await settle(tester);
    expect(find.text('账号已登录'), findsOneWidget, reason: '返回看到的仍是已登录');
    expect(find.text(email), findsOneWidget);
    expect(server.loginRequests, 1, reason: '全程只登录一次');
  });

  testWidgets('添加账号可以取消，登录第二个账号与切换时都留在账号页', (tester) async {
    const first = 'first-onboarding@example.com';
    const second = 'second-onboarding@example.com';
    await tester.runAsync(() => seedAccountOnServer(second));
    await signInFromOnboarding(tester, first);
    final firstSpace = scope!.spaceId;

    await tester.tap(find.text('添加账号'));
    await settle(tester);
    expect(find.widgetWithText(forui.FButton, '登录'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '先在本机用'), findsNothing);
    await enterCredentials(tester, email: second, password: 'wrong-password');
    await tester.tap(find.widgetWithText(forui.FButton, '登录'));
    await pumpUntil(tester, find.textContaining('邮箱或密码不正确'));
    expect(scope!.spaceId, firstSpace);
    await tester.tap(find.widgetWithText(forui.FButton, '继续用当前账号'));
    await settle(tester);
    expect(find.text(first), findsOneWidget, reason: '放弃之后原账号仍然登录');
    expect(server.loginRequests, 2);

    await tester.tap(find.text('添加账号'));
    await settle(tester);
    await enterCredentials(tester, email: second);
    await tester.tap(find.widgetWithText(forui.FButton, '登录'));
    await pumpUntil(tester, find.text(first));
    scope = tester.state<AppScopeState>(find.byType(AppScope));
    await waitReady(tester, scope!);
    await settle(tester);
    expect(find.text('选择外观'), findsNothing);
    expect(find.text('账号已登录'), findsOneWidget);
    expect(find.text(second), findsOneWidget);
    expect(scope!.spaceId, isNot(firstSpace), reason: '两个账号各用自己的空间');
    await tester.runAsync(() async {
      expect(
        (await OnboardingStore(directory.path).read()).stage,
        OnboardingStage.login,
      );
    });

    await tester.tap(find.text(first));
    await pumpUntilCondition(
      tester,
      () =>
          tester.state<AppScopeState>(find.byType(AppScope)).spaceId ==
          firstSpace,
      reason: '切回第一个账号',
    );
    scope = tester.state<AppScopeState>(find.byType(AppScope));
    await waitReady(tester, scope!);
    await pumpUntil(tester, find.text(second));
    await settle(tester);
    expect(find.text('选择外观'), findsNothing);
    expect(find.text(first), findsOneWidget);
    expect(server.loginRequests, 3, reason: '切回第一个账号无需再次登录');
    await tester.tap(find.widgetWithText(forui.FButton, '继续'));
    await pumpUntil(tester, find.text('选择外观'));
  });

  testWidgets('引导页退出可取消，确认后清除当前会话并回到登录表单', (tester) async {
    const email = 'logout-onboarding@example.com';
    await signInFromOnboarding(tester, email);
    final accountSpace = scope!.spaceId;
    await tester.tap(find.widgetWithText(forui.FButton, '退出'));
    await settle(tester);
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(find.text(email), findsOneWidget);
    expect(scope!.spaceId, accountSpace);
    await tester.tap(find.widgetWithText(forui.FButton, '退出'));
    await settle(tester);
    await tester.tap(find.text('确认退出'));
    await pumpUntil(tester, find.widgetWithText(forui.FButton, '登录'));
    scope = tester.state<AppScopeState>(find.byType(AppScope));
    await waitReady(tester, scope!);
    await settle(tester);
    expect(scope!.spaceId, AppSpaces.local);
    expect(find.text(email), findsNothing);
    expect(find.text('先在本机用'), findsOneWidget);
    expect(find.text('选择外观'), findsNothing);
    await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      expect((await account.snapshot()).signedIn, isFalse);
      expect(await account.savedAccounts(), isEmpty);
      expect(
        (await OnboardingStore(directory.path).read()).stage,
        OnboardingStage.login,
      );
    });
  });

  testWidgets('忘记密码不再二次询问，直接打开重设表单', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);

    await enterCredentials(tester, email: 'forgot@example.com');
    tester.testTextInput.hide();
    await tester.tap(find.widgetWithText(forui.FButton, '忘记密码'));
    await pumpUntil(tester, find.text('发送验证码'));
    // 页面过渡走完，下面那一层（引导登录页）才从界面上退下去。
    await settle(tester);

    expect(find.text('找回密码'), findsWidgets, reason: '直接落在找回密码形态，不用进去再点一次');
    expect(
      find.widgetWithText(forui.FButton, '登录'),
      findsNothing,
      reason: '重设表单里没有登录按钮',
    );
    expect(find.text('账号与云同步'), findsNothing, reason: '不显示账号页的其他区块');
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).at(0))
          .controller
          .text,
      'forgot@example.com',
      reason: '登录页填过的邮箱带过去',
    );

    // 第一步只有邮箱与发送按钮；验证码发出之后同一张卡换成第二步。
    expect(find.text('接收验证码'), findsOneWidget);
    expect(find.text('设置新密码'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '发送验证码'));
    await pumpUntil(tester, find.text('重设密码'));
    expect(
      find.byType(EditableText),
      findsNWidgets(3),
      reason: '第二步有邮箱、验证码与新密码',
    );
    expect(find.text('接收验证码'), findsOneWidget, reason: '第一步的进度保留');

    await tester.tap(find.widgetWithText(forui.FButton, '返回登录'));
    await settle(tester);
    expect(find.widgetWithText(forui.FButton, '忘记密码'), findsOneWidget);
    expect(find.text('获取验证码'), findsNothing, reason: '回到密码登录，验证码入口一并收起');

    await tester.binding.handlePopRoute();
    await settle(tester, rounds: 60);
    expect(find.text('登录'), findsWidgets);
    expect(find.text('找回密码'), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(
      tester.widget<EditableText>(editableFields().last).focusNode.hasFocus,
      isFalse,
    );
    expect(
      tester.widget<EditableText>(editableFields().last).controller.text,
      'password123',
    );
    expect(server.loginRequests, 0);
  });

  testWidgets('底部操作区两侧留白相等，主操作贴着右边', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);

    // 底栏离屏幕左右边缘各留 20：按钮宽度跟着文字走，余量留在中间。
    const margin = 20.0;
    const screenWidth = 390.0;
    final local = tester.getRect(find.widgetWithText(forui.FButton, '先在本机用'));
    expect(
      local.right,
      closeTo(screenWidth - margin, 0.5),
      reason: '登录页只有主操作，贴着右边留白',
    );
    expect(local.left, greaterThan(margin), reason: '按钮按文字宽度收窄，不撑满一行');

    await tester.tap(find.widgetWithText(forui.FButton, '先在本机用'));
    await pumpUntil(tester, find.text('选择外观'));
    await settle(tester);

    final back = tester.getRect(find.widgetWithText(forui.FButton, '上一步'));
    final finish = tester.getRect(find.widgetWithText(forui.FButton, '完成'));
    expect(back.left, closeTo(margin, 0.5), reason: '上一步贴着左边留白');
    expect(
      finish.right,
      closeTo(screenWidth - margin, 0.5),
      reason: '完成贴着右边留白',
    );
    expect(
      back.left,
      closeTo(screenWidth - finish.right, 0.5),
      reason: '两侧留白相等，不因两个按钮宽度不同而一边宽一边窄',
    );
  });

  testWidgets('引导顶部进度圆点暴露读屏点击语义', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);

    final handle = tester.ensureSemantics();
    final step = find.byKey(const ValueKey('onboarding-step-1'));
    expect(tester.getSize(step).shortestSide, greaterThanOrEqualTo(44));
    expect(tester.getSemantics(step), isSemantics(hasTapAction: true));
    handle.dispose();
  });

  testWidgets('引导底部操作区采用悬浮液态玻璃胶囊并随步骤切换', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);

    expect(
      find.ancestor(
        of: find.widgetWithText(forui.FButton, '先在本机用'),
        matching: find.byType(ZhixinLiquidGlass),
      ),
      findsNothing,
      reason: '登录页的主操作是表单里的登录按钮，底部的“先在本机用”只是次要的文字按钮',
    );

    await tester.tap(find.widgetWithText(forui.FButton, '先在本机用'));
    await pumpUntil(tester, find.text('选择外观'));

    expect(
      find.ancestor(
        of: find.widgetWithText(forui.FButton, '上一步'),
        matching: find.byType(ZhixinLiquidGlass),
      ),
      findsOneWidget,
      reason: '外观页底部“上一步”采用悬浮液态玻璃胶囊',
    );
    expect(find.widgetWithText(forui.FButton, '完成'), findsOneWidget);

    final pageContext = tester.element(find.byType(OnboardingPage));
    showToast(pageContext, '已保存外观');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final toastRect = tester.getRect(find.byType(forui.FToast));
    final finishRect = tester.getRect(find.widgetWithText(forui.FButton, '完成'));
    expect(
      toastRect.bottom,
      lessThanOrEqualTo(finishRect.top + 0.5),
      reason: '短提示必须避让悬浮引导底栏',
    );
    await tester.pump(const Duration(seconds: 4));
    await settle(tester);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    expect(
      find.byType(BackdropFilter),
      findsNothing,
      reason: '系统开启减少动态效果或高对比度时退回实色表面',
    );
  });

  for (final size in const [Size(390, 844), Size(360, 740)]) {
    testWidgets('登录页在 $size 上不需要滚动', (tester) async {
      await openApp(tester, size: size);
      await agreeInConsent(tester);
      final position = Scrollable.of(tester.element(find.text('登录').first))
          .position;
      expect(
        position.maxScrollExtent,
        0,
        reason: '第一页的说明收成一句之后整页放得下，登录表单与说明都不必滑动',
      );
    });
  }

  testWidgets('外观这一步点选深浅色时底栏不换成进行中', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '先在本机用'));
    await pumpUntil(tester, find.text('选择外观'));
    await settle(tester);

    await tester.tap(find.text('深色'));
    await tester.pump();

    // 写下来的是这台手机的外观偏好，不是这一步的主操作：完成按钮不换成
    // “正在保存…”，也不变灰，选完还可以接着选或者直接完成。
    expect(find.text('正在保存…'), findsNothing);
    expect(
      tester
          .widget<forui.FButton>(find.widgetWithText(forui.FButton, '完成'))
          .onPress,
      isNotNull,
    );
    await settle(tester);
    expect(
      tester
          .widget<ZhixinSegmented<ThemeMode>>(
            find.byType(ZhixinSegmented<ThemeMode>),
          )
          .selected,
      ThemeMode.dark,
    );
  });

  testWidgets('写盘慢过一抬手的时间，完成按钮才换成进行中', (tester) async {
    final store = _SlowOnboardingStore(directory.path);
    await openApp(tester, onboardingStore: store);
    await agreeInConsent(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '先在本机用'));
    await pumpUntil(tester, find.text('选择外观'));
    await settle(tester);

    await tester.tap(find.widgetWithText(forui.FButton, '完成'));
    await tester.pump();
    expect(find.text('正在保存…'), findsNothing, reason: '第一帧不换，免得闪一下');

    // 过了这一段才换成进行中的说法，换的时候由 AnimatedLabel 淡入。
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('正在保存…'), findsOneWidget);
    expect(
      tester
          .widget<forui.FButton>(find.widgetWithText(forui.FButton, '正在保存…'))
          .onPress,
      isNull,
      reason: '真的在写的时候主操作不可用',
    );

    store.release();
    await pumpUntil(tester, find.byType(HomeShell));
  });

  testWidgets('点完成不在按钮上闪一下，写完成标记之后进入首页', (tester) async {
    await openApp(tester);
    await agreeInConsent(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '先在本机用'));
    await pumpUntil(tester, find.text('选择外观'));
    await settle(tester);

    await tester.tap(find.widgetWithText(forui.FButton, '完成'));
    await tester.pump();

    // 写盘一抬手就结束：按钮不换成进行中的说法，也不变灰，免得看起来闪了一下。
    expect(find.text('正在保存…'), findsNothing);
    expect(
      tester
          .widget<forui.FButton>(find.widgetWithText(forui.FButton, '完成'))
          .onPress,
      isNotNull,
    );

    await pumpUntil(tester, find.byType(HomeShell));
    await tester.runAsync(() async {
      expect(
        (await OnboardingStore(directory.path).read()).completed,
        isTrue,
        reason: '点完成写完成标记，之后再启动直接进首页',
      );
    });
  });
}

/// 完成标记的写盘要等用例放行；其余写入照常。
class _SlowOnboardingStore extends OnboardingStore {
  _SlowOnboardingStore(super.filesDir);

  final _released = Completer<void>();

  void release() => _released.complete();

  @override
  Future<void> write(OnboardingRecord record) async {
    if (record.completed) await _released.future;
    await super.write(record);
  }
}

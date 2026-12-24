import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ui/design/zhixin_switch.dart';
import 'package:zhixin/ui/features/home_shell.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/settings_page.dart';
import 'package:zhixin/ui/features/study_surface.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 流体云（学习进度通知）、设置开关与首页快捷入口的失败与恢复路径。
void main() {
  registerWorkspaceTests();

  String? pending;
  var allowed = true;
  var channelBlocked = false;
  var asked = false;
  var supportsPromotion = true;
  var promoteAllowed = true;
  var settingsOpened = false;
  var promotionOpened = false;
  var trackThrows = false;
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    pending = null;
    calls.clear();
    allowed = true;
    channelBlocked = false;
    asked = false;
    supportsPromotion = true;
    promoteAllowed = true;
    settingsOpened = false;
    promotionOpened = false;
    trackThrows = false;
    messenger.setMockMethodCallHandler(StudySurface.channel, (call) async {
      calls.add(call);
      if (call.method == 'take') {
        final key = pending;
        pending = null;
        return key;
      }
      if (call.method == 'notificationStatus') {
        return {
          'enabled': allowed,
          'channelBlocked': channelBlocked,
          'asked': asked,
          'supportsPromotion': supportsPromotion,
          'canPromote': promoteAllowed,
        };
      }
      if (call.method == 'track') {
        if (trackThrows) {
          throw PlatformException(code: 'channel_error', message: '通道不可用');
        }
        return allowed;
      }
      if (call.method == 'settings') return settingsOpened;
      if (call.method == 'promotionSettings') return promotionOpened;
      if (call.method == 'canPromote') return promoteAllowed;
      if (call.method == 'finish') return allowed;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(StudySurface.channel, null);
  });

  Future<void> deliver(WidgetTester tester, String key) async {
    pending = key;
    await messenger.handlePlatformMessage(
      StudySurface.channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('ready')),
      (_) {},
    );
    await settle(tester);
  }

  Future<void> openSettingsFromHome(WidgetTester tester) async {
    Navigator.of(tester.element(find.byType(HomeShell)))
        .push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
    await waitFor(tester, find.text('回答进度通知'), rounds: 300);
    await tester.pumpAndSettle();
  }

  testWidgets('设置里默认开启回答进度通知，关闭后立即撤掉当前提示', (tester) async {
    await openApp(tester);
    final request = LlmCancelToken();
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'id',
      request,
    );
    expect(calls.where((call) => call.method == 'track'), hasLength(1));

    await openSettingsFromHome(tester);
    final toggle = find.ancestor(
      of: find.text('回答进度通知'),
      matching: find.byType(ZhixinSwitch),
    );
    expect(tester.widget<ZhixinSwitch>(toggle).value, isTrue);

    await tester.tap(find.text('回答进度通知'));
    for (var round = 0; round < 200; round++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      if (!tester.widget<ZhixinSwitch>(toggle).value) break;
    }
    expect(tester.widget<ZhixinSwitch>(toggle).value, isFalse);
    expect(
      await tester.runAsync(() => scope!.settings.edit.progressNotification()),
      isFalse,
    );
    expect(
      calls.where((call) => call.method == 'clear').length,
      1,
      reason: '关闭开关后立即撤掉在途进度提示',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android 尚未索取权限时不提示系统通知未开启', (tester) async {
    allowed = false;
    asked = false;
    await openApp(tester);
    await openSettingsFromHome(tester);

    expect(find.text('系统通知未开启'), findsNothing);
    expect(find.text('实时更新（流体云）'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android 已索取权限但通知未开启时，设置里可跳系统设置且失败时说明', (tester) async {
    allowed = false;
    asked = true;
    await openApp(tester);
    await openSettingsFromHome(tester);

    expect(find.text('系统通知未开启'), findsOneWidget);
    expect(find.textContaining('不开启也能在对话中查看回答'), findsOneWidget);
    await tester.tap(find.text('系统通知未开启'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      calls.where((call) => call.method == 'settings').length,
      1,
      reason: '动作行要真的去打开通知设置',
    );
    expect(find.text('请在系统设置中查看知新的通知权限'), findsOneWidget);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android 不允许实时更新时，设置里可跳开启入口且失败时说明', (tester) async {
    promoteAllowed = false;
    await openApp(tester);
    await openSettingsFromHome(tester);

    expect(find.text('实时更新（流体云）'), findsOneWidget);
    expect(find.textContaining('不开启仍可在通知栏查看'), findsOneWidget);
    await tester.tap(find.text('实时更新（流体云）'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      calls.where((call) => call.method == 'promotionSettings').length,
      1,
      reason: '动作行要真的去打开实时活动设置',
    );
    expect(find.text('请在系统设置的通知页里打开“流体云显示实时活动”'), findsOneWidget);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('再次跟踪同一次请求不重复发布也不弹提示', (tester) async {
    await openApp(tester);
    final request = LlmCancelToken();
    final context = tester.element(find.byType(HomeShell));
    await StudySurface.track(context, 'id', request);
    await StudySurface.track(context, 'id', request);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('已开启本次回答的进度通知'), findsNothing);
    expect(
      calls.where((call) => call.method == 'track').length,
      1,
      reason: '同一次请求不重复发布通知',
    );
    StudySurface.finish(request);
    await tester.pump();
    expect(calls.where((call) => call.method == 'clear').length, 1);
    // 结束之后同一次请求可以重新跟踪。
    await StudySurface.track(context, 'id', request);
    await tester.pump();
    expect(calls.where((call) => call.method == 'track').length, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('通知通道报错时静默放弃且不弹提示，不把异常抛到界面', (tester) async {
    trackThrows = true;
    await openApp(tester);
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'id',
      LlmCancelToken(),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.textContaining('未开启通知'), findsNothing);
    expect(find.text('通知设置'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('下一题在没有待办时说明，有到期题目时打开学习页', (tester) async {
    await openApp(tester);
    // 这一条只看提示本身，不需要等提示与其他收尾一起停下。
    pending = 'next';
    await messenger.handlePlatformMessage(
      StudySurface.channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('ready')),
      (_) {},
    );
    await tester.pump();
    for (var i = 0; i < 60 && find.text('当前没有待办').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await advanceAsync(
        tester,
        scope!.testing.gate,
        const Duration(milliseconds: 20),
      );
    }
    expect(find.text('当前没有待办'), findsOneWidget);
    await clearToasts(tester);

    // 到期题目进首页待办，下一题入口据此打开这道题的作答页。
    final questionId = (await tester.runAsync(
      () => scope!.testing.questions.create(
        stem: '今天到期的题目',
        intervalDays: 1,
        nextReviewAt: DateTime.now().subtract(const Duration(days: 1)),
      ),
    ))!;
    await deliver(tester, 'next');
    expect(find.byType(LearningPage), findsOneWidget);
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      questionId,
    );
    expect(tester.takeException(), isNull);
  });
}

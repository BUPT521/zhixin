import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ui/features/home_shell.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/study_surface.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 流体云（学习进度通知）与首页快捷入口的失败与恢复路径。
void main() {
  registerWorkspaceTests();

  String? pending;
  var allowed = true;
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

  tearDown(
    () => messenger.setMockMethodCallHandler(StudySurface.channel, null),
  );

  Future<void> deliver(WidgetTester tester, String key) async {
    pending = key;
    await messenger.handlePlatformMessage(
      StudySurface.channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('ready')),
      (_) {},
    );
    await settle(tester);
  }

  Future<void> tapToastAction(WidgetTester tester, String label) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text(label).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('提示未开启时去设置，没有打开设置就再说明一次', (tester) async {
    allowed = false;
    await openApp(tester);
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'id',
      LlmCancelToken(),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('未开启通知'), findsOneWidget);

    // 点“通知设置”之后系统设置没有打开：说明去哪里看，不说已开启。
    await tapToastAction(tester, '通知设置');
    expect(
      calls.where((call) => call.method == 'settings').length,
      1,
      reason: '动作按钮要真的去打开通知设置',
    );
    expect(find.text('请在系统设置中查看知新的通知权限'), findsOneWidget);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统不允许实时更新时去开启，没有打开就再说明一次', (tester) async {
    promoteAllowed = false;
    await openApp(tester);
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'id',
      LlmCancelToken(),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('系统还没允许实时更新'), findsOneWidget);

    await tapToastAction(tester, '去开启');
    expect(
      calls.where((call) => call.method == 'promotionSettings').length,
      1,
      reason: '动作按钮要真的去打开实时活动设置',
    );
    expect(find.text('请在系统设置的通知页里打开“流体云显示实时活动”'), findsOneWidget);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('再次跟踪同一次请求只提示已开启，关闭提示即结束跟踪', (tester) async {
    await openApp(tester);
    final request = LlmCancelToken();
    final context = tester.element(find.byType(HomeShell));
    await StudySurface.track(context, 'id', request);
    await tester.pump();
    await StudySurface.track(context, 'id', request);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('已开启本次回答的进度通知'), findsWidgets);
    expect(find.text('关闭提示'), findsWidgets);
    expect(
      calls.where((call) => call.method == 'track').length,
      1,
      reason: '同一次请求不重复发布通知',
    );

    await tester.tap(find.text('关闭提示').last);
    await tester.pump();
    expect(calls.where((call) => call.method == 'clear').length, 1);
    // 结束之后同一次请求可以重新跟踪，不再只是提示已开启。
    await StudySurface.track(context, 'id', request);
    await tester.pump();
    expect(calls.where((call) => call.method == 'track').length, 2);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('通知通道报错时按未开启说明，不把异常抛到界面', (tester) async {
    trackThrows = true;
    await openApp(tester);
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'id',
      LlmCancelToken(),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.textContaining('未开启通知'), findsOneWidget);
    expect(find.text('通知设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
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

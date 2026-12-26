import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/home_shell.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/study_surface.dart';
import 'package:zhixin/ui/shared/copy.dart';

import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();
  String? pending;
  Completer<void>? delayNextTake;
  var allowed = true;
  var promoteAllowed = true;
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    pending = null;
    delayNextTake = null;
    calls.clear();
    allowed = true;
    promoteAllowed = true;
    messenger.setMockMethodCallHandler(StudySurface.channel, (call) async {
      calls.add(call);
      if (call.method == 'take') {
        final key = pending;
        pending = null;
        final delay = delayNextTake;
        delayNextTake = null;
        if (delay != null) await delay.future;
        return key;
      }
      if (call.method == 'track' || call.method == 'finish') return allowed;
      if (call.method == 'canPromote') return promoteAllowed;
      return null;
    });
  });

  tearDown(
    () => messenger.setMockMethodCallHandler(StudySurface.channel, null),
  );

  Future<void> deliver(WidgetTester tester, String? key) async {
    pending = key;
    await messenger.handlePlatformMessage(
      StudySurface.channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('ready')),
      (_) {},
    );
    await settle(tester);
  }

  testWidgets('冷启动的新建入口切到对话页编辑框，不发送也不写入记录', (tester) async {
    pending = 'new';
    await openApp(tester);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(find.byKey(const ValueKey('now-composer-input')), findsOneWidget);
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      0,
    );
    expect(pending, isNull);
    expect(
      await tester.runAsync(() => scope!.study.continueLast.load()),
      isEmpty,
    );
  });

  testWidgets('换库前请求的系统入口迟到时不会切换新空间的页面', (tester) async {
    await openApp(tester);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      1,
    );
    final delay = delayNextTake = Completer<void>();
    await deliver(tester, 'new');
    expect(delayNextTake, isNull);
    scope!.dataVersion.value++;
    delay.complete();
    await settle(tester);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      1,
    );

    await deliver(tester, 'new');
    expect(find.byType(DiscussionPage), findsNothing);
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      0,
    );
  });

  testWidgets('较新系统操作优先，重复就绪的空响应不吞掉有效操作', (tester) async {
    await openApp(tester);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    final first = delayNextTake = Completer<void>();
    await deliver(tester, 'new');
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      1,
    );
    await deliver(tester, 'live-expired');
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      0,
    );
    // 在旧请求返回前切回学习库，旧的 'new' 迟到后不能再把页面切回对话页。
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      1,
    );
    first.complete();
    await settle(tester);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      1,
    );

    final second = delayNextTake = Completer<void>();
    await deliver(tester, 'new');
    await deliver(tester, null);
    second.complete();
    await settle(tester);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      0,
    );
  });

  testWidgets('已有窗口重新查询最近记录，旧进度提示无法指定讨论编号', (tester) async {
    await openApp(tester);
    final id = await tester.runAsync(
      () => scope!.testing.conversations.create(title: '测试讨论'),
    );
    await deliver(tester, 'live-$id');
    expect(find.byType(DiscussionPage), findsNothing);
    await deliver(tester, 'resume');
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      id,
    );
  });

  testWidgets('最近学习在应用内选择后打开对应讨论', (tester) async {
    await openApp(tester);
    final id = await tester.runAsync(
      () => scope!.testing.conversations.create(title: '积分换元'),
    );
    await deliver(tester, 'recent');
    await tester.tap(find.text('积分换元').last);
    await settle(tester);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      id,
    );
  });

  testWidgets('拒绝通知后不再发布结果，仍保留应用内入口', (tester) async {
    allowed = false;
    await openApp(tester);
    final request = LlmCancelToken();
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'id',
      request,
    );
    StudySurface.finish(request, complete: true);
    await settle(tester);
    expect(calls.where((call) => call.method == 'finish'), isEmpty);
    expect(find.byType(HomeShell), findsOneWidget);
  });

  testWidgets('桌面的开始复习直接打开到期题，不被人工待办排在前面', (tester) async {
    await openApp(tester);
    final id = await tester.runAsync(() async {
      final linked = await scope!.testing.questions.create(
        stem: '已经有个人安排',
        nextReviewAt: DateTime.now().toUtc().subtract(const Duration(days: 2)),
      );
      await scope!.testing.tasks.createItem(title: '看第三章', questionId: linked);
      return scope!.testing.questions.create(
        stem: '已经到期',
        nextReviewAt: DateTime.now().toUtc().subtract(const Duration(days: 1)),
      );
    });
    await deliver(tester, 'review');
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      id,
    );
  });

  testWidgets('桌面的复习建议失效后不开其他待办，个人入口仍可回到原题', (tester) async {
    await openApp(tester);
    final id = await tester.runAsync(() async {
      final question = await scope!.testing.questions.create(
        stem: '已经另有安排',
        nextReviewAt: DateTime.now().toUtc().subtract(const Duration(days: 2)),
      );
      await scope!.testing.tasks.createItem(
        title: '按我安排的日期重做',
        questionId: question,
      );
      return question;
    });
    await deliver(tester, 'review');
    expect(find.byType(LearningPage), findsNothing);
    expect(find.byType(DiscussionPage), findsNothing);
    await deliver(tester, 'todo');
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      id,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('过期的查看待办入口不会误开复习建议', (tester) async {
    await openApp(tester);
    await tester.runAsync(
      () => scope!.testing.questions.create(
        stem: '只有建议没有待办',
        nextReviewAt: DateTime.now().toUtc().subtract(const Duration(days: 1)),
      ),
    );
    await deliver(tester, 'todo');
    expect(find.byType(LearningPage), findsNothing);
    expect(find.byType(DiscussionPage), findsNothing);
    await deliver(tester, 'review');
    expect(find.byType(LearningPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面小组件只收到待办数与到期时刻，写入之后随之更新', (tester) async {
    await openApp(tester);
    Map<Object?, Object?> desk() =>
        calls.lastWhere((call) => call.method == 'desk').arguments as Map;
    expect(desk(), {'todo': 0, 'due': <int>[]});

    final now = DateTime.now().toUtc();
    final overdue = now.subtract(const Duration(days: 1));
    final tomorrow = now.add(const Duration(days: 1));
    await tester.runAsync(() async {
      final repositories = scope!.testing;
      await repositories.tasks.createItem(title: '看第三章');
      final question = await repositories.questions.create(
        stem: '已经到期',
        nextReviewAt: overdue,
      );
      // 关联了到期题的待办与那道题只算一件事。
      await repositories.tasks.createItem(title: '重做', questionId: question);
      final future = await repositories.questions.create(
        stem: '明天',
        nextReviewAt: tomorrow,
      );
      await repositories.tasks.createItem(title: '今天先复习', questionId: future);
      await repositories.questions.create(stem: '建议一', nextReviewAt: overdue);
      await repositories.questions.create(stem: '建议二', nextReviewAt: tomorrow);
      await repositories.questions.create(
        stem: '超出范围',
        nextReviewAt: now.add(const Duration(days: 60)),
      );
    });
    await settle(tester);
    expect(desk().keys, unorderedEquals(['todo', 'due']));
    expect(desk()['todo'], 3);
    final due = (desk()['due']! as List).cast<int>();
    expect(due, hasLength(2));
    expect(due.first, closeTo(overdue.millisecondsSinceEpoch, 1000));
    expect(due.last, closeTo(tomorrow.millisecondsSinceEpoch, 1000));
  });

  testWidgets('关闭回答进度通知后不再请求发布进度通知，也不弹提示', (tester) async {
    promoteAllowed = false;
    await openApp(tester);
    await tester.runAsync(
      () => scope!.settings.edit.setProgressNotification(false),
    );
    await settle(tester);
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'id',
      LlmCancelToken(),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls.where((call) => call.method == 'track'), isEmpty);
    expect(find.textContaining('流体云'), findsNothing);
    expect(find.textContaining('已开启本次回答的进度通知'), findsNothing);
  });

  testWidgets('关闭开关时立即撤掉在途进度通知并停止后续阶段更新', (tester) async {
    await openApp(tester);
    final progress = AnswerProgress();
    final request = LlmCancelToken(progress: progress);
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'id',
      request,
    );
    expect(calls.where((call) => call.method == 'track'), hasLength(1));

    StudySurface.setEnabled(false);
    progress.report(AnswerPhase.writing);
    await settle(tester);
    expect(calls.where((call) => call.method == 'clear'), hasLength(1));
    expect(calls.where((call) => call.method == 'phase'), isEmpty);
  });

  testWidgets('设置流关闭通知后撤回已有提示，重新开启只跟踪新回答', (tester) async {
    await openApp(tester);
    final context = tester.element(find.byType(HomeShell));
    final progress = AnswerProgress();
    final request = LlmCancelToken(progress: progress);
    await StudySurface.track(context, 'first', request);
    expect(calls.where((call) => call.method == 'track'), hasLength(1));

    await tester.runAsync(
      () => scope!.settings.edit.setProgressNotification(false),
    );
    await settle(tester);
    progress.report(AnswerPhase.writing);
    StudySurface.finish(request, complete: true);
    await tester.pump();
    expect(calls.where((call) => call.method == 'phase'), isEmpty);
    expect(calls.where((call) => call.method == 'clear'), hasLength(1));

    await tester.runAsync(
      () => scope!.settings.edit.setProgressNotification(true),
    );
    await settle(tester);
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'second',
      LlmCancelToken(),
    );
    expect(calls.where((call) => call.method == 'track'), hasLength(2));
  });

  testWidgets('后台回答中断时更新同一条提示，点击返回原讨论', (tester) async {
    await openApp(tester);
    final id = await tester.runAsync(
      () => scope!.testing.conversations.create(title: '原讨论'),
    );
    final request = LlmCancelToken();
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      id!,
      request,
    );
    final key =
        (calls.lastWhere((call) => call.method == 'track').arguments
                as Map)['token']
            as String;
    await deliver(tester, 'new');
    StudySurface.finish(request, complete: false);
    await tester.pump();
    expect(
      calls.singleWhere((call) => call.method == 'finish').arguments,
      isFalse,
    );
    // 真实场景里跟踪绑定的是发起请求的讨论页路由；这里再推入一页，
    // 模拟用户离开原页面后再点通知回到原讨论。
    unawaited(
      Navigator.of(
        tester.element(find.byType(HomeShell)),
      ).push(MaterialPageRoute<void>(builder: (_) => const SizedBox.shrink())),
    );
    await settle(tester);
    await deliver(tester, key);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      id,
    );
  });

  testWidgets('原讨论不存在时仍消费提示，后续完成事件不会重新发布', (tester) async {
    await openApp(tester);
    final request = LlmCancelToken();
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'missing',
      request,
    );
    final key =
        (calls.singleWhere((call) => call.method == 'track').arguments
                as Map)['token']
            as String;
    await deliver(tester, 'new');
    await deliver(tester, key);
    StudySurface.finish(request, complete: true);
    await settle(tester);
    expect(calls.where((call) => call.method == 'clear'), hasLength(1));
    expect(calls.where((call) => call.method == 'finish'), isEmpty);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      0,
    );
  });

  testWidgets('中途跟踪沿用当前阶段，连续正文只更新一次，关闭后不再更新', (tester) async {
    await openApp(tester);
    final progress = AnswerProgress()..report(AnswerPhase.reading);
    final request = LlmCancelToken(progress: progress);
    await StudySurface.track(
      tester.element(find.byType(HomeShell)),
      'private-id',
      request,
    );
    final payload =
        calls.singleWhere((c) => c.method == 'track').arguments as Map;
    expect(payload.keys, unorderedEquals(['token', 'phase', 'elapsedMs']));
    expect(payload['phase'], 'reading');
    expect(payload['elapsedMs'], greaterThanOrEqualTo(0));
    progress.report(AnswerPhase.writing);
    progress.report(AnswerPhase.writing);
    StudySurface.finish(request);
    progress.report(AnswerPhase.thinking);
    await tester.pump();
    expect(calls.singleWhere((c) => c.method == 'phase').arguments, {
      'token': payload['token'],
      'phase': 'writing',
    });
    await clearToasts(tester);
  });

  testWidgets('旧请求不影响新提示，换库时撤掉提示', (tester) async {
    await openApp(tester);
    final context = tester.element(find.byType(HomeShell));
    final first = LlmCancelToken(progress: AnswerProgress());
    final second = LlmCancelToken(progress: AnswerProgress());
    await StudySurface.track(context, 'private-id', first);
    await StudySurface.track(context, 'another-private-id', second);
    final tokens = calls
        .where((call) => call.method == 'track')
        .map((call) => (call.arguments as Map)['token'])
        .toSet();
    expect(tokens, hasLength(2));
    expect(tokens, everyElement(matches(RegExp(r'^live-[0-9a-f]{32}$'))));
    first.progress!.report(AnswerPhase.writing);
    StudySurface.finish(first);
    expect(calls.where((call) => call.method == 'phase'), isEmpty);
    expect(calls.where((call) => call.method == 'clear'), isEmpty);
    scope!.dataVersion.value++;
    await settle(tester);
    expect(calls.where((call) => call.method == 'clear'), hasLength(1));
    await deliver(tester, tokens.last as String);
    expect(find.byType(DiscussionPage), findsNothing);
  });
}

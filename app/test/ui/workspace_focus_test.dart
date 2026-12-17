import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/focus_surface.dart';
import 'package:zhixin/ui/features/materials_page.dart';

import '../support/test_db.dart';
import 'workspace_support.dart';

/// 推进到条件成立：计时运行期间不能等界面完全静止，周期刷新本身就会一直画帧。
Future<void> until(
  WidgetTester tester,
  bool Function() done, {
  int rounds = 240,
}) async {
  for (var round = 0; round < rounds; round++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    if (done()) return;
  }
  fail('等待条件成立超时');
}

void main() {
  registerWorkspaceTests();

  setUp(() {
    FocusSurface.posted.value = null;
  });

  Future<String> openConversation(WidgetTester tester) async {
    late String conversationId;
    await tester.runAsync(() async {
      conversationId = await scope!.chat.discussion.createConversation(
        title: '专注计时',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '读一章概率',
      );
    });
    return conversationId;
  }

  Future<void> openPage(WidgetTester tester, Widget page) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(MaterialPageRoute<void>(builder: (_) => page));
    await tester.pump();
    // 顶栏的上下文条按高度展开，页面过渡也还在走；等这几段动画落定再点。
    await until(
      tester,
      () => find
          .byKey(const ValueKey('focus-timer-capsule'))
          .evaluate()
          .isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 900));
  }

  testWidgets('顶栏专注胶囊开始、暂停、继续与结束，写进专注学习时长', (tester) async {
    final clock = MutableTestClock();
    await openApp(tester, clock: clock.call, size: const Size(390, 1100));
    addTearDown(() => scope?.study.focus.dispose());
    final conversationId = await openConversation(tester);
    await openPage(tester, DiscussionPage(conversationId: conversationId));
    expect(find.text('专注'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('focus-timer-capsule')));
    await until(tester, () => find.text('正计时').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 900));
    await tester.tap(find.text('正计时'));
    await until(tester, () => scope!.study.focus.isRunning);
    await tester.pump(const Duration(milliseconds: 500));

    clock.advance(const Duration(seconds: 65));
    await until(tester, () => find.text('01:05').evaluate().isNotEmpty);
    // 通知不可用时只降级说明，计时照常走。
    await until(
      tester,
      () => find.textContaining('系统通知没有开启').evaluate().isNotEmpty,
    );

    await tester.tap(find.text('暂停'));
    await until(tester, () => scope!.study.focus.isPaused);
    await tester.pump(const Duration(milliseconds: 500));
    clock.advance(const Duration(minutes: 10));
    await tester.pump(const Duration(seconds: 2));
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('focus-timer-elapsed')))
          .data,
      '01:05',
      reason: '暂停之后读数停住',
    );

    await tester.tap(find.text('继续'));
    await until(tester, () => scope!.study.focus.isRunning);
    await tester.pump(const Duration(milliseconds: 500));
    clock.advance(const Duration(seconds: 10));
    await until(tester, () => find.text('01:15').evaluate().isNotEmpty);

    await tester.tap(find.text('结束并记录'));
    await until(tester, () => !scope!.study.focus.isActive);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('已记录专注 2 分钟'), findsOneWidget);
    expect(
      await tester.runAsync(
        () => scope!.testing.db.rawQuery(
          'SELECT mode, duration_seconds FROM study_log',
        ),
      ),
      [
        {'mode': 'focus', 'duration_seconds': 75},
      ],
    );
    // 结束之后回到空闲态，胶囊重新写“专注”。
    expect(find.text('专注'), findsOneWidget);
    await clearToasts(tester);
  });

  testWidgets('离开讨论打开材料页，顶栏接着显示同一份计时读数', (tester) async {
    final clock = MutableTestClock();
    await openApp(tester, clock: clock.call, size: const Size(390, 1100));
    addTearDown(() => scope?.study.focus.dispose());
    late String materialId;
    await tester.runAsync(() async {
      materialId = await scope!.testing.materials.createWithPages(
        title: '概率讲义',
        pages: const [],
      );
      await scope!.study.focus.start();
    });
    clock.advance(const Duration(seconds: 125));

    final conversationId = await openConversation(tester);
    await openPage(tester, DiscussionPage(conversationId: conversationId));
    await until(tester, () => find.text('02:05').evaluate().isNotEmpty);

    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.pop();
    await tester.pump();
    await openPage(tester, MaterialDetailPage(materialId: materialId));
    await until(tester, () => find.text('02:05').evaluate().isNotEmpty);
    expect(find.text('02:05'), findsOneWidget);

    await tester.tap(find.text('02:05'));
    await until(tester, () => find.text('专注计时').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 900));
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('focus-timer-elapsed')))
          .data,
      '02:05',
    );
    await tester.tap(find.text('暂停'));
    await until(tester, () => scope!.study.focus.isPaused);
    await settle(tester);
    expect(
      await tester.runAsync(
        () => scope!.testing.db.rawQuery('SELECT COUNT(*) AS c FROM study_log'),
      ),
      [
        {'c': 0},
      ],
      reason: '暂停不写学习记录，结束才结算',
    );
  });

  testWidgets('系统通知可用时发送状态并更新读数，不显示降级说明', (tester) async {
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(FocusSurface.channel, (call) async {
          calls.add(call.method);
          return call.method == 'sync' ? true : null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(FocusSurface.channel, null),
    );
    final clock = MutableTestClock();
    await openApp(tester, clock: clock.call, size: const Size(390, 1100));
    addTearDown(() => scope?.study.focus.dispose());
    final conversationId = await openConversation(tester);
    await openPage(tester, DiscussionPage(conversationId: conversationId));
    await until(
      tester,
      () => find
          .byKey(const ValueKey('focus-timer-capsule'))
          .evaluate()
          .isNotEmpty,
    );

    await tester.tap(find.byKey(const ValueKey('focus-timer-capsule')));
    await until(tester, () => find.text('正计时').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 900));
    await tester.tap(find.text('正计时'));
    await until(tester, () => scope!.study.focus.isRunning);
    await tester.pump(const Duration(milliseconds: 500));
    await until(tester, () => FocusSurface.posted.value == true);

    expect(calls, contains('sync'));
    await tester.pump();
    expect(find.textContaining('系统通知没有开启'), findsNothing);

    await tester.tap(find.text('暂停'));
    await until(tester, () => scope!.study.focus.isPaused);
    await tester.pump(const Duration(milliseconds: 500));
  });
}

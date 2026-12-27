import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/continue_service.dart';
import 'package:zhixin/ui/shared/live_view.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/ui/features/memory_page.dart';
import 'package:zhixin/ui/features/now_page.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 订阅跟随写入更新（ADR-0014）：对话首屏摘要与记忆页。
///
/// 写入走 [seed]：真异步区里写库，随后 pump 到回填结束。重读在发出通知的
/// 执行区里跑，因此与写入同一条事件循环排队，不会与页面测试的假异步互等。
void main() {
  registerWorkspaceTests();

  /// 推进到所有读取、回填与过渡动画结束。
  ///
  /// 等的是应用自己的访问队列：页面读取都排在应用根上，队列清空之后再画几帧，
  /// 不再按固定时长反复等。
  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  /// 在真异步区里写库，再 pump 到订阅的重读回填完成。
  Future<T> seed<T>(WidgetTester tester, Future<T> Function() action) async {
    final result = await tester.runAsync(action);
    await settle(tester);
    return result as T;
  }

  Future<void> openApp(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    Clock? clock,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(ZhixinApp(clock: clock));
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settle(tester);
  }

  testWidgets('首页刷新失败只提示一次，保留原位置和已有操作', (tester) async {
    await openApp(tester);
    final home = tester.widget<LiveView<NowHome>>(
      find.byType(LiveView<NowHome>),
    );
    final starter = find.text('想从哪里开始？');
    final before = tester.getRect(starter);
    home.onError!(StateError('refresh'), StackTrace.current);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.getRect(starter), before);
    expect(find.byKey(const ValueKey('now-load-failure')), findsNothing);
    expect(find.textContaining('稍后会自动重试'), findsOneWidget);
    expect(find.textContaining('可以点重试'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });

  testWidgets('对话首屏跟随写入更新，不需要手动重读', (tester) async {
    await openApp(tester, size: const Size(390, 2400));
    expect(find.text('想从哪里开始？'), findsOneWidget);
    expect(find.text('拍一道题'), findsOneWidget);
    const greetings = {'早上好。', '中午好。', '下午好。', '晚上好。', '你好。'};
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-greeting'))).data,
      isIn(greetings),
    );

    final conversationId = await seed(tester, () async {
      final id = await scope!.chat.discussion.createConversation(title: '条件概率');
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '为什么条件概率要除以条件事件发生的概率？',
      );
      return id;
    });
    expect(conversationId, isNotEmpty);
    final now = find.byType(NowPage);
    expect(
      find.descendant(of: now, matching: find.text('条件概率')),
      findsOneWidget,
    );
    expect(find.descendant(of: now, matching: find.text('0 道题')), findsNothing);
    expect(
      find.descendant(of: now, matching: find.text('最近讨论')),
      findsOneWidget,
    );
    // 库非空之后问候不再写起步引导，空库的三条起步动作换成新对话引导。
    expect(find.text('想从哪里开始？'), findsNothing);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-greeting'))).data,
      isNot(contains('从一道题、一份讲义或一个问题开始')),
    );
    expect(find.byKey(const ValueKey('now-dialogue-guide')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('待办写进之后出现在待办区块，完成之后收起', (tester) async {
    await openApp(
      tester,
      clock: () => DateTime(2026, 12, 17, 9),
      size: const Size(390, 1600),
    );
    final itemId = await seed(
      tester,
      () => scope!.testing.tasks.createItem(
        title: '整理第三章条件概率例题',
        startAt: DateTime(2026, 12, 17),
      ),
    );

    expect(find.byKey(ValueKey('now-todo-$itemId')), findsOneWidget);
    expect(find.text('整理第三章条件概率例题'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('还没有待办'), findsNothing);

    await seed(
      tester,
      () => scope!.study.plan.setStatus(itemId, PlanItemStatus.done),
    );
    expect(find.byKey(ValueKey('now-todo-$itemId')), findsNothing);
    expect(find.text('整理第三章条件概率例题'), findsNothing);
    expect(find.text('添加待办'), findsOneWidget);
    expect(find.text('还没有待办'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记忆页跟随订阅更新：新增之后页面显示这条记忆', (tester) async {
    await openApp(tester);
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(MaterialPageRoute<void>(builder: (_) => const MemoryPage()));
    await settle(tester);
    expect(find.byType(MemoryPage), findsOneWidget);
    expect(find.text('还没有学习记忆'), findsOneWidget);
    expect(find.text('搭子建议的记忆，经你确认后才会保存。'), findsOneWidget);

    // 新增写进库，页面跟随订阅重读：空状态换成这条记忆，常驻标记出现。
    final result = await seed(
      tester,
      () => scope!.memory.edit.add(isPinned: true, content: '先给提示，再看完整解答'),
    );
    expect(result.changed, isTrue);
    expect(find.text('先给提示，再看完整解答'), findsOneWidget);
    expect(find.text('还没有学习记忆'), findsNothing);
    expect(find.text('置顶常驻'), findsOneWidget);
    expect(find.text('置顶'), findsNothing);
    expect(find.textContaining('长期有效'), findsNothing);
    expect(tester.takeException(), isNull);

    // 撤销之后页面回到空状态。
    await seed(tester, () => scope!.data.undo.undoReceipt(result.receiptId!));
    expect(find.text('先给提示，再看完整解答'), findsNothing);
    expect(find.text('还没有学习记忆'), findsOneWidget);
  });
}

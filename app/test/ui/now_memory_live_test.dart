import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/rules/time_policy.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/memory_page.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 订阅跟随写入更新（ADR-0014）：首页摘要、记忆、记忆建议与系统学习四页。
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

  testWidgets('首页摘要跟随写入更新，不需要手动重读', (tester) async {
    await openApp(tester, size: const Size(390, 2400));
    expect(find.text('先做一件事'), findsOneWidget);
    expect(find.text('拍一道题'), findsOneWidget);
    expect(find.text('今天的复习做完了'), findsNothing);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-greeting'))).data,
      contains('从一道题或一份讲义开始'),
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
    expect(
      find.descendant(of: now, matching: find.text('0 道题')),
      findsOneWidget,
    );
    expect(find.descendant(of: now, matching: find.text('讨论')), findsOneWidget);
    // 讨论不是草稿、计时或快到期事项，问候不再抢话；空库起步动作与完成态收起。
    expect(find.text('先做一件事'), findsNothing);
    expect(find.text('今天的复习做完了'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-greeting'))).data,
      isNot(contains('从一道题或一份讲义开始')),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('草稿写进作答之后出现在接着来，提交之后收起', (tester) async {
    await openApp(
      tester,
      clock: () => DateTime(2026, 12, 17, 9),
      size: const Size(390, 1600),
    );
    late String attemptId;
    final questionId = await seed(tester, () async {
      final id = await scope!.testing.questions.create(stem: '求 ∫₀¹ x·eˣ dx');
      final attempt = await scope!.testing.attempts.ensureOpen(
        id,
        draftText: '先写到这里',
      );
      attemptId = attempt.id;
      return id;
    });

    expect(
      find.byKey(ValueKey('now-continue-draft-$questionId')),
      findsOneWidget,
    );
    expect(find.text('求 ∫₀¹ x·eˣ dx'), findsOneWidget);
    expect(find.text('草稿未提交'), findsOneWidget);
    expect(find.text('刚刚'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-greeting'))).data,
      '早上好。还有一份草稿还没交。',
    );

    await seed(
      tester,
      () => scope!.testing.attempts.submit(attemptId, answerText: '答案'),
    );
    expect(
      find.byKey(ValueKey('now-continue-draft-$questionId')),
      findsNothing,
    );
    expect(find.text('草稿未提交'), findsNothing);
    expect(find.text('接着来'), findsNothing);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-greeting'))).data,
      '早上好。',
    );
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
    expect(find.textContaining('搭子会在使用中逐步记住'), findsOneWidget);

    // 新增写进库，页面跟随订阅重读：空状态换成这条记忆，常驻标记出现。
    final result = await seed(
      tester,
      () => scope!.memory.edit.add(isPinned: true, content: '先给提示，再看完整解答'),
    );
    expect(result.changed, isTrue);
    expect(find.text('先给提示，再看完整解答'), findsOneWidget);
    expect(find.text('还没有学习记忆'), findsNothing);
    expect(find.text('置顶'), findsWidgets);
    expect(tester.takeException(), isNull);

    // 撤销之后页面回到空状态。
    await seed(tester, () => scope!.data.undo.undoReceipt(result.receiptId!));
    expect(find.text('先给提示，再看完整解答'), findsNothing);
    expect(find.text('还没有学习记忆'), findsOneWidget);
  });
}

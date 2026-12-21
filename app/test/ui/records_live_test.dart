import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/restore_helpers.dart';
import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 学习库改成订阅之后，页面之外的写入与“回到旧数据”都由数据层重读（ADR-0014）。
///
/// 写入放在 `tester.runAsync` 的真异步区，页面不点右上角刷新、不切栏、不返回重进；
/// 撤销与整库恢复同样只靠订阅带回重读。
///
/// 记录本身（`conversation`）不在单项撤销支持的表里（见
/// `application/undo_guards/revision_table_undo_guard.dart` 的允许表与
/// `workspace_flow_test` 里“conversation 的改动暂不支持单项撤销”那条），
/// 因此撤销这一段改用学习库同一屏里的目标筛选条验证：目标新增会形成可撤销的提交，
/// 撤销之后筛选条与讨论归属都按当前数据重读。
void main() {
  registerWorkspaceTests();

  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  /// 轮询到目标控件出现；读取与回填都在后台完成，不能只靠 pumpAndSettle 收尾。
  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  /// 轮询到目标控件消失；用于撤销之后等订阅重读。
  Future<void> pumpUntilGone(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isEmpty) return;
    }
    fail('等待界面消失超时：$finder');
  }

  /// 在真异步区里写库，再 pump 到订阅的重读回填完成。
  Future<T> seed<T>(WidgetTester tester, Future<T> Function() action) async {
    final result = await tester.runAsync(action);
    await settle(tester);
    return result as T;
  }

  Future<void> openApp(
    WidgetTester tester, {
    DateTime Function()? clock,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ZhixinApp(clock: clock ?? () => DateTime(2026, 11, 16, 9)),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settle(tester);
  }

  /// 进入学习库；默认落在讨论页签，空库写“还没有讨论”。
  Future<void> openLibrary(WidgetTester tester) async {
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
  }

  /// 切到学习库的讨论页签。
  Future<void> openDiscussions(WidgetTester tester) async {
    await tester.tap(find.text(recordsTabDiscussions).hitTestable());
    await settle(tester);
  }

  testWidgets('页面之外的写入之后，学习库不用手动刷新就出现这条讨论与题目', (tester) async {
    await openApp(tester);
    await openLibrary(tester);
    expect(find.text(emptyDiscussions), findsOneWidget);

    // 一条讨论：标题写进讨论页签的列表标题。
    final conversationId = await seed(tester, () async {
      final id = await scope!.chat.discussion.createConversation(
        title: '条件概率为什么这么算',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '为什么条件概率要除以条件事件发生的概率？',
      );
      return id;
    });
    expect(conversationId, isNotEmpty);
    await pumpUntil(tester, find.text('条件概率为什么这么算'));
    expect(find.text(emptyDiscussions), findsNothing);

    // 一道题：写在“题目”页签里，讨论列表不受影响。
    await seed(tester, () => scope!.chat.learning.capture(stem: '求条件概率'));
    expect(find.text('条件概率为什么这么算'), findsOneWidget);
    expect(find.text('求条件概率'), findsNothing);
    await tester.tap(find.text(recordsTabQuestions).hitTestable());
    await settle(tester);
    await pumpUntil(tester, find.text('求条件概率'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('讨论页签只列自由讨论，求助线程不出现', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final free = await scope!.chat.discussion.createConversation(
        title: '条件概率的讨论',
      );
      await scope!.testing.conversations.append(
        free,
        role: MessageRole.user,
        content: '为什么除以条件事件发生的概率',
      );
      // 求助线程是提示或讲解时新建的，最后消息更晚，不过滤会排到列表最前。
      final questionId = await scope!.chat.learning.capture(stem: '求助线程的题目');
      final attempt = await scope!.chat.learning.openAttempt(questionId);
      final help = await scope!.testing.conversations.create(
        title: '这道题的求助',
        attemptId: attempt.id,
      );
      await scope!.testing.conversations.append(
        help,
        role: MessageRole.user,
        content: '这一步怎么算',
      );
    });
    await openLibrary(tester);
    await openDiscussions(tester);
    await pumpUntil(tester, find.text('条件概率的讨论'));

    expect(find.text('这道题的求助'), findsNothing);
    expect(find.text('这一步怎么算'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('翻过页之后清空学习库之外的一条讨论，已经读出的旧页跟着重读', (tester) async {
    await openApp(tester);
    // 先写 32 条：第一页 30 条，第二页 2 条。后写的排在前面。
    final ids = <String, String>{};
    await tester.runAsync(() async {
      for (var index = 1; index <= 32; index++) {
        final title = '记录 ${index.toString().padLeft(2, '0')}';
        final id = await scope!.chat.discussion.createConversation(
          title: title,
        );
        await scope!.testing.conversations.append(
          id,
          role: MessageRole.user,
          content: '第 $index 条记录的内容',
        );
        ids[title] = id;
      }
    });

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await openDiscussions(tester);
    await pumpUntil(tester, find.text('记录 32'));
    final list = find.byKey(const ValueKey('records-discussions-list'));
    for (var round = 0; round < 12; round++) {
      if (find.text('记录 01').evaluate().isNotEmpty) break;
      await tester.drag(list, const Offset(0, -400));
      await tester.pump(const Duration(milliseconds: 200));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      await tester.pump();
    }
    await pumpUntil(tester, find.text('记录 01'));
    expect(find.text('记录 02'), findsOneWidget);
    expect(find.text('记录 01'), findsOneWidget);

    // 清掉第二页里的一条：它已经离开数据库，不能继续留在已经读出的旧页里。
    await seed(tester, () => scope!.chat.discussion.clear(ids['记录 02']!));
    await settle(tester);
    expect(find.text('记录 02'), findsNothing);
    expect(find.text('记录 01'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('讨论按自然日分组，零点后的记录不再并到前一天', (tester) async {
    // 时钟先停在零点前，再拨到零点后：两条讨论的最近更新时间分属两天。
    var now = DateTime(2026, 11, 15, 23, 30);
    await openApp(tester, clock: () => now);
    await seed(
      tester,
      () => scope!.chat.discussion.createConversation(title: '零点前的讨论'),
    );
    now = DateTime(2026, 11, 16, 0, 30);
    await seed(
      tester,
      () => scope!.chat.discussion.createConversation(title: '零点后的讨论'),
    );
    // 分组以“今天”为 11 月 16 日计算：凌晨 1 点的记录按自然日算当天。
    now = DateTime(2026, 11, 16, 1, 0);

    await openLibrary(tester);
    await openDiscussions(tester);
    await pumpUntil(tester, find.text('零点后的讨论'));
    expect(find.text('零点前的讨论'), findsOneWidget);
    expect(find.textContaining('今天 ·'), findsOneWidget);
    expect(find.textContaining('昨天 ·'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('撤销与整库恢复之后，学习库按当前数据重读', (tester) async {
    await openApp(tester);
    await openLibrary(tester);

    // 目标也是这一屏读出来的：新增之后筛选条里多出一个可选目标。
    final created = await tester.runAsync(
      () => scope!.study.plan.addGoal(title: '线代复习'),
    );
    await settle(tester);
    await pumpUntil(tester, find.text('线代复习'));

    // 撤销这次新增：筛选条回到当前数据。
    await tester.runAsync(
      () => scope!.data.undo.undoReceipt(created!.receiptId!),
    );
    await settle(tester);
    await pumpUntilGone(tester, find.text('线代复习'));
    expect(find.text('线代复习'), findsNothing);

    // 先留一份备份，再写一条不留在备份里的讨论：恢复之后它应当从列表消失。
    await openDiscussions(tester);
    await seed(tester, () async {
      final id = await scope!.chat.discussion.createConversation(
        title: '恢复前写下的讨论',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '这条记录会留在恢复点里。',
      );
    });
    await pumpUntil(tester, find.text('恢复前写下的讨论'));

    final bytes = (await tester.runAsync(() => scope!.data.exportPackage()))!;

    await seed(tester, () async {
      final id = await scope!.chat.discussion.createConversation(
        title: '恢复之后不该保留的讨论',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '这条记录写在备份之后。',
      );
    });
    await pumpUntil(tester, find.text('恢复之后不该保留的讨论'));

    // 整库恢复换掉连接：订阅跟着新连接重读，屏幕上的列表回到备份时的数据。
    final restored = await tester.runAsync(
      () => restoreFromBytes(scope!.data, bytes),
    );
    expect(
      restored!.isSuccess,
      isTrue,
      reason: restored.failureOrNull?.message ?? '',
    );
    await settle(tester);
    await pumpUntil(tester, find.text('恢复前写下的讨论'));
    expect(find.text('恢复之后不该保留的讨论'), findsNothing);
    expect(tester.takeException(), isNull);
    // 让最后一次重读收尾，再关闭测试库。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
  });
}

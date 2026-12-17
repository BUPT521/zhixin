import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/models/chat_message.dart';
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
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settle(tester);
  }

  testWidgets('首页摘要跟随写入更新，不需要手动重读', (tester) async {
    await openApp(tester, size: const Size(390, 2400));
    expect(find.text('拍一道题问我'), findsOneWidget);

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
    expect(find.text('条件概率'), findsOneWidget);
    expect(find.textContaining('上次问：为什么条件概率'), findsOneWidget);
    // 继续入口出现之后问候的第二句跟着换：空库时那句“拍一道题……”不再出现，
    // 改成接着上一条讨论。
    expect(find.textContaining('上次停在《条件概率》'), findsOneWidget);
    expect(find.textContaining('拍一道题、导入一份材料'), findsNothing);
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

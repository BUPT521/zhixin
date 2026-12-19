import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/design/zhixin_side_rail.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/library_detail_pane.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 平板与横屏（界面重设计方案第 6 节）：左侧竖排导航、学习库左右分栏、题目页
/// 两栏，以及分屏变窄时退回单栏。
void main() {
  registerWorkspaceTests();

  const tablet = Size(1180, 820);
  const phone = Size(390, 844);

  Finder inPane(Finder finder) =>
      find.descendant(of: find.byType(LibraryDetailPane), matching: finder);

  Future<void> resize(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    await settle(tester);
  }

  Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
    for (var round = 0; round < 200; round++) {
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

  testWidgets('宽屏左侧竖排导航，学习库点题在右栏打开，关闭回到空白说明', (tester) async {
    await openApp(tester, size: tablet);
    await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '求极限 lim(x→0) sin x / x'),
    );
    await settle(tester);

    expect(find.byType(ZhixinSideRail), findsOneWidget);
    expect(find.byType(ZhixinBottomBar), findsNothing);
    await preview(tester, 'wide-now');

    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinSideRail),
        matching: find.byKey(const ValueKey('side-rail-1')),
      ),
    );
    await settle(tester);
    expect(find.byType(RecordsPage), findsOneWidget);
    expect(inPane(find.byKey(const ValueKey('library-pane-empty'))), findsOne);

    await tester.tap(find.text('求极限 lim(x→0) sin x / x').first);
    await pumpUntil(tester, inPane(find.byType(LearningPage)));
    await settle(tester);
    // 题目页留在右栏，列表仍在左边，选中的那一行垫了浅底。
    expect(inPane(find.byType(LearningPage)), findsOneWidget);
    expect(find.byKey(const ValueKey('records-row-selected')), findsOneWidget);
    expect(find.byKey(const ValueKey('records-questions-list')), findsOne);
    await preview(tester, 'wide-library-question');

    // 右栏第一页的返回画成关闭，关掉回到空白说明。
    final close = inPane(find.byKey(const ValueKey('zhixin-header-back')));
    expect(find.bySemanticsLabel('关闭'), findsWidgets);
    await tester.tap(close);
    await settle(tester);
    expect(inPane(find.byType(LearningPage)), findsNothing);
    expect(inPane(find.byKey(const ValueKey('library-pane-empty'))), findsOne);
    expect(find.byKey(const ValueKey('records-row-selected')), findsNothing);
  });

  testWidgets('分屏变窄时右栏的题目改为整页打开，再变宽时题目页排成两栏', (tester) async {
    await openApp(tester, size: tablet);
    await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '计算定积分 ∫0^1 x dx'),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);
    await tester.tap(find.text('计算定积分 ∫0^1 x dx').first);
    await pumpUntil(tester, inPane(find.byType(LearningPage)));
    await settle(tester);

    await resize(tester, phone);
    await pumpUntil(tester, find.byType(LearningPage));
    await settle(tester);
    expect(find.byType(LibraryDetailPane), findsNothing);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-wide')), findsNothing);

    await resize(tester, tablet);
    expect(find.byKey(const ValueKey('learning-wide')), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-work-scroll')), findsOneWidget);
    await preview(tester, 'wide-learning-two-columns');

    // 回到学习库，底栏已经换成侧栏，列表仍在。
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')).last);
    await settle(tester);
    expect(find.byType(ZhixinSideRail), findsOneWidget);
    expect(find.text(tabLearning), findsWidgets);
  });

  testWidgets('材料与讨论也在右栏打开，换一项时右栏跟着换', (tester) async {
    await openApp(tester, size: tablet);
    await tester.runAsync(() async {
      await scope!.library.material.create(title: '高等数学讲义');
      final id = await scope!.chat.discussion.createConversation(
        title: '泰勒展开的余项',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '拉格朗日余项怎么估计',
      );
    });
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);

    await tester.tap(find.text('材料').first);
    await settle(tester);
    // 还没有任何一页的材料不写“第 1 / 0 页”。
    expect(find.text('纯文本 · 还没有原文'), findsOneWidget);
    expect(find.textContaining('/ 0 页'), findsNothing);
    await tester.tap(find.text('高等数学讲义').first);
    await pumpUntil(tester, inPane(find.byType(MaterialDetailPage)));
    await settle(tester);
    expect(find.byKey(const ValueKey('records-row-selected')), findsOneWidget);
    await preview(tester, 'wide-library-material');

    await tester.tap(find.text('讨论').first);
    await settle(tester);
    await tester.tap(find.text('泰勒展开的余项').first);
    await pumpUntil(tester, inPane(find.byType(DiscussionPage)));
    await settle(tester);
    expect(inPane(find.byType(MaterialDetailPage)), findsNothing);
    expect(find.byKey(const ValueKey('records-row-selected')), findsOneWidget);
    await preview(tester, 'wide-library-discussion');
  });

  testWidgets('窄浮窗下题目操作条分两排，提交作答保持整行不省略', (tester) async {
    await openApp(tester, size: const Size(306, 620));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '窄浮窗操作条检查题'),
    ))!;
    await tester.runAsync(() async {
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => LearningPage(questionId: questionId),
        ),
      );
    });
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('learning-submit-button')),
    );
    await settle(tester);

    final hint = tester.getRect(
      find.byKey(const ValueKey('learning-hint-button')),
    );
    final check = tester.getRect(
      find.byKey(const ValueKey('learning-check-button')),
    );
    final submit = tester.getRect(
      find.byKey(const ValueKey('learning-submit-button')),
    );

    expect(find.text('检查这一步'), findsOneWidget);
    expect(find.text('提交作答'), findsOneWidget);
    expect(hint.top, moreOrLessEquals(check.top, epsilon: 0.5));
    expect(submit.top, greaterThan(check.bottom));
    // 提交键独占第二排，宽度接近整条玻璃操作条，而不是被压缩后显示省略号。
    expect(submit.width, greaterThan(check.width * 1.8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('上下分屏矮窗口里学习库把筛选并入一行，整条题目可滚动到玻璃底栏上方', (tester) async {
    // 真机上半屏仍有 40dp 状态栏；它不缩短窗口高度，但占掉页面顶部留白。
    tester.view.viewPadding = const FakeViewPadding(top: 40);
    tester.view.padding = const FakeViewPadding(top: 40);
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
    await openApp(tester, size: const Size(363, 372));
    await tester.runAsync(() async {
      await scope!.chat.learning.capture(stem: '已知 a+b=3，ab=2，求 a^2+b^2 的值。');
      await scope!.chat.learning.capture(
        stem: '若 f(x)=x^2+1，且 x 取正整数，求 f(2)+f(3) 的值并说明理由。',
      );
    });
    await settle(tester);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);

    final list = find.byKey(const ValueKey('records-questions-list'));
    expect(list, findsOne);
    expect(find.byKey(const ValueKey('records-filter-tag')), findsOne);
    expect(find.byKey(const ValueKey('records-filter-mastery')), findsOne);
    expect(find.byKey(const ValueKey('records-filter-due')), findsOne);
    final bar = tester.getRect(find.byType(ZhixinBottomBar));
    final viewport = tester.getRect(list);
    final rows = find.descendant(
      of: list,
      matching: find.byType(ZhixinInteractiveRow),
    );
    expect(rows, findsNWidgets(2));
    debugPrint(
      'COMPACT rects viewport=$viewport bar=$bar rows=${[for (final row in rows.evaluate()) tester.getRect(find.byElementPredicate((e) => identical(e, row)))]}',
    );

    // 首屏就有一条完整题目位于玻璃底栏上方，而不是只露出被裁掉的标题。
    final first = tester.getRect(rows.first);
    expect(first.top, greaterThanOrEqualTo(viewport.top));
    expect(first.bottom, lessThanOrEqualTo(bar.top));

    // 滚到真正的列表末端后，最后一条也能完整停在底栏上方并留出间距。
    await tester.drag(list, const Offset(0, -280));
    await settle(tester);
    final last = tester.getRect(rows.last);
    expect(last.top, greaterThanOrEqualTo(viewport.top));
    expect(last.bottom, lessThanOrEqualTo(bar.top));

    // 高度不足时筛选仍在同一横条中，横向滑动即可触达并打开原有面板。
    final goalBar = find.byKey(const ValueKey('records-goal-bar'));
    await tester.drag(goalBar, const Offset(-420, 0));
    await settle(tester);
    final mastery = find.byKey(const ValueKey('records-filter-mastery'));
    final masteryRect = tester.getRect(mastery);
    expect(masteryRect.left, greaterThanOrEqualTo(0));
    expect(masteryRect.right, lessThanOrEqualTo(363));
    await tester.tap(mastery);
    await settle(tester);
    expect(find.textContaining('只筛学习库里的题目'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('上下分屏矮窗口里材料与讨论列表同样不压到玻璃底栏', (tester) async {
    tester.view.viewPadding = const FakeViewPadding(top: 40);
    tester.view.padding = const FakeViewPadding(top: 40);
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
    await openApp(tester, size: const Size(363, 372));
    await tester.runAsync(() async {
      await scope!.library.material.create(title: '矮分屏第一份材料');
      await scope!.library.material.create(title: '矮分屏第二份材料');
      final first = await scope!.chat.discussion.createConversation(
        title: '矮分屏第一条讨论',
      );
      final second = await scope!.chat.discussion.createConversation(
        title: '矮分屏第二条讨论',
      );
      for (final id in [first, second]) {
        await scope!.testing.conversations.append(
          id,
          role: MessageRole.user,
          content: '这条讨论用于检查上下分屏的文字没有被底栏遮住。',
        );
      }
    });
    await settle(tester);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);

    final bar = tester.getRect(find.byType(ZhixinBottomBar));

    Future<void> expectRowsClearBar(String tab, String listKey) async {
      await tester.tap(find.text(tab).first);
      await settle(tester);
      final list = find.byKey(ValueKey(listKey));
      expect(list, findsOne);
      final viewport = tester.getRect(list);
      final rows = find.descendant(
        of: list,
        matching: find.byType(ZhixinInteractiveRow),
      );
      expect(rows, findsNWidgets(2), reason: '$tab应有两行');
      final first = tester.getRect(rows.first);
      expect(
        first.top,
        greaterThanOrEqualTo(viewport.top),
        reason: '$tab首行上沿不能被固定栏裁掉',
      );
      expect(
        first.bottom,
        lessThanOrEqualTo(bar.top),
        reason: '$tab首行下沿不能被底栏遮住',
      );
      await tester.fling(list, const Offset(0, -280), 1000);
      await settle(tester);
      final last = tester.getRect(rows.last);
      expect(
        last.top,
        greaterThanOrEqualTo(viewport.top),
        reason: '$tab滚动到底后末行上沿应仍可见',
      );
      expect(
        last.bottom,
        lessThanOrEqualTo(bar.top),
        reason: '$tab末行应完整停在底栏上方',
      );
    }

    await expectRowsClearBar('材料', 'records-materials-list');
    await expectRowsClearBar('讨论', 'records-discussions-list');
    expect(tester.takeException(), isNull);
  });
}

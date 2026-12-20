import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/design/zhixin_side_rail.dart';
import 'package:zhixin/ui/features/now_widgets.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart' show EmptyCard;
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

  void setSafeArea(WidgetTester tester, FakeViewPadding safe) {
    tester.view.viewPadding = safe;
    tester.view.padding = safe;
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
  }

  testWidgets('平板横屏今天页分栏并在窄屏恢复', (tester) async {
    await openApp(tester, size: tablet);
    await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '平板上的快到期事项',
        startAt: DateTime.now().add(const Duration(days: 1)),
      ),
    );
    await settle(tester);
    final left = find.byKey(const ValueKey('now-column-left'));
    final right = find.byKey(const ValueKey('now-column-right'));
    final review = find.byKey(const ValueKey('now-review-primary'));
    final upcoming = find.text('快到期的事项');
    expect(find.descendant(of: left, matching: review), findsOneWidget);
    expect(find.descendant(of: right, matching: upcoming), findsOneWidget);
    expect(tester.getRect(left).right, lessThan(tester.getRect(right).left));
    expect(review.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await resize(tester, phone);
    expect(right, findsNothing);
    expect(find.descendant(of: left, matching: upcoming), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  for (final landscape in [true, false]) {
    testWidgets('${landscape ? "横屏" : "上半屏"}复习与状态可滚到输入区上方，主动抽查可点击', (
      tester,
    ) async {
      await openApp(tester, size: phone);
      await tester.runAsync(() => scope!.chat.learning.capture(stem: '短窗口抽查题'));
      await settle(tester);
      setSafeArea(
        tester,
        landscape
            ? const FakeViewPadding(left: 36, right: 12, bottom: 20)
            : const FakeViewPadding(top: 40),
      );
      await resize(
        tester,
        landscape ? const Size(873, 393) : const Size(363, 372),
      );
      final scroll = find.byKey(const PageStorageKey('now-scroll'));
      final viewport = tester.getRect(scroll);
      final note = tester.getRect(
        find.byKey(const ValueKey('now-signed-out-note')),
      );
      final composer = tester.getRect(find.byType(NowComposerBar));
      final review = find.byKey(const ValueKey('now-review-primary'));
      expect(
        viewport.top,
        greaterThanOrEqualTo(tester.getRect(find.byType(NowHeader)).bottom),
      );
      expect(viewport.bottom, lessThanOrEqualTo(note.top));
      expect(note.bottom, lessThanOrEqualTo(composer.top));
      if (landscape) {
        final rail = tester.getRect(find.byType(ZhixinSideRail));
        expect(viewport.left, greaterThan(rail.right));
        expect(tester.getRect(review).left, greaterThan(rail.right));
        expect(composer.left, greaterThan(rail.right));
        expect(composer.right, lessThanOrEqualTo(873 - 12));
        expect(composer.bottom, lessThanOrEqualTo(393 - 20));
      } else {
        expect(
          composer.bottom,
          lessThanOrEqualTo(tester.getRect(find.byType(ZhixinBottomBar)).top),
        );
      }
      Future<void> reveal(Finder target) async {
        await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
        await settle(tester);
        final rect = tester.getRect(target);
        expect(rect.top, greaterThanOrEqualTo(viewport.top));
        expect(rect.bottom, lessThanOrEqualTo(viewport.bottom));
      }

      await reveal(review);
      expect(find.text('主动抽查').hitTestable(), findsOneWidget);
      await tester.tap(review);
      await settle(tester);
      expect(
        find.byKey(const ValueKey('active-review-confirm')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('上半屏跨越 479、480、481 时滚到底可见完整内容，抽查和键盘可用', (tester) async {
    setSafeArea(tester, const FakeViewPadding(top: 40, bottom: 16));
    await openApp(tester, size: const Size(390, 479));
    await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '边界测试事项',
        startAt: DateTime.now().add(const Duration(days: 1)),
      ),
    );
    await settle(tester);
    addTearDown(tester.view.resetViewInsets);
    final scroll = find.byKey(const PageStorageKey('now-scroll'));
    final action = find.byKey(const ValueKey('now-review-primary'));
    final section = find.text('快到期的事项');
    final composer = find.byType(NowComposerBar);
    // 状态栏 40、手势区 16、顶栏 56，窗口高 592 时正文可用高度恰为 480。
    for (final height in [479.0, 480.0, 481.0, 591.0, 592.0, 593.0, 479.0]) {
      await resize(tester, Size(390, height));
      final viewport = tester.getRect(scroll);
      final headerBottom = tester.getRect(find.byType(NowHeader)).bottom;
      final noteTop = tester
          .getRect(find.byKey(const ValueKey('now-signed-out-note')))
          .top;
      if (height < 592) {
        expect(viewport.top, greaterThanOrEqualTo(headerBottom));
        expect(viewport.bottom, lessThanOrEqualTo(noteTop));
      } else {
        expect(viewport.height, height);
      }
      expect(
        tester.getRect(composer).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(ZhixinBottomBar)).top),
      );
      await tester.drag(scroll, const Offset(0, -600));
      await settle(tester);
      final position = tester
          .widget<CustomScrollView>(scroll)
          .controller!
          .position;
      expect(position.extentAfter, 0);
      expect(tester.getRect(section).top, greaterThanOrEqualTo(headerBottom));
      expect(tester.getRect(section).bottom, lessThanOrEqualTo(noteTop));
      await Scrollable.ensureVisible(tester.element(action), alignment: 0.5);
      await settle(tester);
      expect(tester.getRect(action).top, greaterThanOrEqualTo(headerBottom));
      expect(tester.getRect(action).bottom, lessThanOrEqualTo(noteTop));
      expect(action.hitTestable(), findsOneWidget);
      await tester.tap(action);
      await settle(tester);
      final confirm = find.byKey(const ValueKey('active-review-confirm'));
      expect(confirm, findsOneWidget);
      Navigator.of(tester.element(confirm)).pop();
      await settle(tester);
      await tester.enterText(editableFields().first, '边界输入');
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await settle(tester);
      final send = find.byKey(const ValueKey('now-composer-send'));
      expect(send.hitTestable(), findsOneWidget);
      expect(tester.getRect(composer).bottom, lessThanOrEqualTo(height - 260));
      if (height < 592) {
        expect(
          tester.getRect(scroll).bottom,
          lessThanOrEqualTo(tester.getRect(composer).top),
        );
      }
      expect(tester.getRect(composer).top, greaterThanOrEqualTo(headerBottom));
      tester.view.resetViewInsets();
      tester.testTextInput.hide();
      await settle(tester);
      expect(find.text('边界输入'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('横屏键盘上方保留输入和发送，竖屏恢复草稿', (tester) async {
    setSafeArea(tester, const FakeViewPadding(left: 36, top: 24, bottom: 16));
    await openApp(tester, size: const Size(844, 390));
    await tester.enterText(editableFields().first, '横屏草稿');
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    addTearDown(tester.view.resetViewInsets);
    await settle(tester);
    final send = find.byKey(const ValueKey('now-composer-send'));
    expect(send.hitTestable(), findsOneWidget);
    expect(tester.getRect(send).bottom, lessThanOrEqualTo(150));
    expect(
      tester.widget<EditableText>(editableFields().first).focusNode.hasFocus,
      isTrue,
    );
    tester.view.resetViewInsets();
    tester.view.resetViewPadding();
    tester.view.resetPadding();
    await resize(tester, phone);
    expect(find.text('横屏草稿'), findsOneWidget);
    expect(find.byType(ZhixinBottomBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('横屏侧栏宽度和新建入口', (tester) async {
    setSafeArea(tester, const FakeViewPadding(left: 36, top: 24, bottom: 24));
    await openApp(tester, size: const Size(844, 360));
    final slot = find.byKey(const ValueKey('side-rail-0'));
    final create = find.byKey(const ValueKey('side-rail-create'));
    expect(tester.getSize(slot).width, 48);
    expect(tester.getCenter(create).dx, tester.getCenter(slot).dx);
    await tester.tap(create);
    await settle(tester);
    expect(find.byKey(const ValueKey('quick-create-question')), findsOneWidget);
    expect(find.byKey(const ValueKey('quick-create-material')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('quick-create-discussion')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    Navigator.of(tester.element(create)).pop();
    await settle(tester);
    await resize(tester, const Size(844, 260));
    await tester.ensureVisible(create);
    await settle(tester);
    expect(create.hitTestable(), findsOneWidget);
    await tester.tap(create);
    await settle(tester);
    expect(find.byKey(const ValueKey('quick-create-question')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('横屏学习库三种空卡片的操作首屏可点，避开底部手势区', (tester) async {
    setSafeArea(tester, const FakeViewPadding(left: 36, top: 24, bottom: 24));
    await openApp(tester, size: const Size(844, 360));
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);
    for (final (tab, label) in [
      ('题目', '贴一道题'),
      ('材料', '导入材料'),
      ('讨论', '去今天提问'),
    ]) {
      await tester.tap(find.text(tab).first);
      await settle(tester);
      final card = find.byType(EmptyCard);
      final action = find.descendant(of: card, matching: find.text(label));
      expect(action.hitTestable(), findsOneWidget);
      expect(tester.getRect(card).bottom, lessThanOrEqualTo(360 - 24));
      expect(
        tester.getRect(card).left,
        greaterThan(tester.getRect(find.byType(ZhixinSideRail)).right),
      );
    }
    expect(tester.takeException(), isNull);
  });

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
      matching: find.byType(ZhixinInteractiveRow, skipOffstage: false),
      skipOffstage: false,
    );
    expect(rows, findsNWidgets(2));
    expect(viewport.bottom, lessThanOrEqualTo(bar.top));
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
        matching: find.byType(ZhixinInteractiveRow, skipOffstage: false),
        skipOffstage: false,
      );
      expect(viewport.bottom, lessThanOrEqualTo(bar.top));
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

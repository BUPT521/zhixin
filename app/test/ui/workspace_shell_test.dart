import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/features/all_items_page.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/goal_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/now_widgets.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_composer.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/design/zhixin_segmented.dart';

import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  Finder bottomTab(String label) => find.descendant(
    of: find.byType(ZhixinBottomBar),
    matching: find.text(label),
  );

  Future<void> openLibrary(WidgetTester tester) async {
    await tester.tap(bottomTab(tabLearning));
    await settle(tester);
  }

  Future<void> openTab(WidgetTester tester, RecordsTab tab) async {
    const labels = {
      RecordsTab.questions: recordsTabQuestions,
      RecordsTab.materials: recordsTabMaterials,
      RecordsTab.discussions: recordsTabDiscussions,
    };
    await tester.tap(find.text(labels[tab]!).hitTestable().first);
    await settle(tester);
  }

  testWidgets('底栏三栏：今天、学习库与我的；学习库默认题目页签，右侧查找与新增', (tester) async {
    await openApp(tester);

    final bar = find.byType(ZhixinBottomBar);
    expect(bar, findsOneWidget);
    expect(bottomTab(tabNow), findsOneWidget);
    expect(bottomTab(tabLearning), findsOneWidget);
    expect(bottomTab(tabMine), findsOneWidget);
    expect(bottomTab('安排'), findsNothing);
    expect(bottomTab('现在'), findsNothing);
    expect(tester.widget<ZhixinBottomBar>(bar).index, 0);
    expect(find.byType(NowPage), findsOneWidget);

    await openLibrary(tester);
    expect(tester.widget<ZhixinBottomBar>(bar).index, 1);
    expect(find.byType(RecordsPage), findsOneWidget);
    // 标题是“学习库”，默认题目页签。
    expect(
      find.descendant(
        of: find.byType(ZhixinHeader),
        matching: find.text(tabLearning),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ZhixinSegmented<RecordsTab>>(
            find.byType(ZhixinSegmented<RecordsTab>),
          )
          .selected,
      RecordsTab.questions,
    );
    expect(find.text(emptyQuestions), findsOneWidget);
    // 右侧只有查找与新增两枚动作，没有旧的漏斗筛选按钮。
    final search = find.byKey(const ValueKey('records-search-entry'));
    final add = find.byKey(const ValueKey('records-add-entry'));
    expect(search, findsOneWidget);
    expect(add, findsOneWidget);
    expect(
      find.descendant(of: find.byType(ZhixinHeader), matching: search),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(ZhixinHeader), matching: add),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('records-filter-entry')), findsNothing);
    expect(find.byKey(const ValueKey('plan-search-entry')), findsNothing);
    expect(find.byKey(const ValueKey('plan-filter-entry')), findsNothing);
    // 目标筛选条：全部与新建目标都在题目页签上方。
    expect(find.byKey(const ValueKey('records-goal-chip-all')), findsOneWidget);
    expect(find.byKey(const ValueKey('records-goal-chip-add')), findsOneWidget);

    // 材料页签有自己的空态；标题栏新增变成导入材料的入口。
    await openTab(tester, RecordsTab.materials);
    expect(find.text(emptyMaterials), findsOneWidget);
    await tester.tap(add);
    await settle(tester);
    expect(find.text('从 PDF 导入'), findsOneWidget);
    expect(find.text('从 Word 导入'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);

    // 讨论页签有自己的空态，新增打开新建讨论。
    await openTab(tester, RecordsTab.discussions);
    expect(find.text(emptyDiscussions), findsOneWidget);
    expect(tester.widget<ZhixinBottomBar>(bar).index, 1);

    // 切到“我的”：第三栏索引为 2。
    await tester.tap(bottomTab(tabMine));
    await settle(tester);
    expect(tester.widget<ZhixinBottomBar>(bar).index, 2);
    expect(find.byType(NowPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('材料从学习库标题栏导入，菜单里选粘贴原文打开导入框', (tester) async {
    await openApp(tester);
    await openLibrary(tester);
    await openTab(tester, RecordsTab.materials);

    await tester.tap(find.text('导入材料').first);
    await settle(tester);
    expect(find.text('粘贴原文'), findsOneWidget);
    await tester.tap(find.text('粘贴原文'));
    await settle(tester);
    expect(find.text('材料名称'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('底栏右侧加号打开新建菜单，分别进入材料、讨论与题目的新建入口', (tester) async {
    await openApp(tester);
    final create = find.byKey(const ValueKey('bottom-bar-create'));
    expect(create, findsOneWidget);

    Future<void> openCreateMenu() async {
      await tester.tap(create);
      await settle(tester);
    }

    await openCreateMenu();
    expect(find.byKey(const ValueKey('quick-create-material')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('quick-create-discussion')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('quick-create-question')), findsOneWidget);
    expect(find.text('新建材料'), findsOneWidget);
    expect(find.text('新建讨论'), findsOneWidget);
    expect(find.text('新建题目'), findsOneWidget);

    // 新建题目：打开现有的贴题表单，保存之后才写入并进入学习页。
    await tester.tap(find.byKey(const ValueKey('quick-create-question')));
    await settle(tester);
    expect(find.text('贴一道题'), findsOneWidget);
    expect(find.text('题目内容（文字或图片）'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('贴一道题'), findsNothing);

    // 新建讨论：直接进入一条尚未写入记录的新讨论，输入条等待第一条消息。
    await openCreateMenu();
    await tester.tap(find.byKey(const ValueKey('quick-create-discussion')));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('新讨论'), findsWidgets);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(DiscussionPage), findsNothing);

    // 新建材料：切到学习库的材料页签并沿用原来的导入菜单与表单。
    await openCreateMenu();
    await tester.tap(find.byKey(const ValueKey('quick-create-material')));
    await settle(tester);
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      1,
      reason: '新建材料从学习库的材料页签进入',
    );
    expect(
      tester
          .widget<ZhixinSegmented<RecordsTab>>(
            find.byType(ZhixinSegmented<RecordsTab>),
          )
          .selected,
      RecordsTab.materials,
    );
    expect(find.byKey(const ValueKey('material-import-paste')), findsOneWidget);
    expect(find.text('粘贴原文'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页入口直达材料页签，切栏之后首页输入仍保留', (tester) async {
    await openApp(tester);
    await tester.enterText(editableFields().first, '保留这个问题');
    tester.testTextInput.hide();
    await settle(tester);

    // 空库首屏的“导入一份讲义”走学习库的材料页签。
    await tester.tap(find.byKey(const ValueKey('now-start-import')));
    await settle(tester);
    expect(find.byType(RecordsPage), findsOneWidget);
    expect(
      tester
          .widget<ZhixinSegmented<RecordsTab>>(
            find.byType(ZhixinSegmented<RecordsTab>),
          )
          .selected,
      RecordsTab.materials,
    );
    expect(find.text(emptyMaterials), findsOneWidget);

    await tester.tap(bottomTab(tabNow));
    await settle(tester);
    expect(find.text('保留这个问题'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('今天页的“全部事项”进入全部事项页，事项按截止日期分组', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '快到期的事项',
        dueAt: DateTime.now().add(const Duration(days: 1)),
      );
    });
    await settle(tester);
    final entry = find.byKey(const ValueKey('now-all-items'));
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await settle(tester);
    expect(find.byType(AllItemsPage), findsOneWidget);
    expect(find.text('全部事项'), findsWidgets);
    expect(find.text('快到期的事项'), findsOneWidget);
    expect(find.text('三天内'), findsOneWidget);
    expect(find.byKey(const ValueKey('all-items-add-entry')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final reduceMotion in [false, true]) {
    testWidgets('材料页签预读之后第一次打开直接是内容（减少动态效果：$reduceMotion）', (tester) async {
      tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduceMotion);
      addTearDown(
        tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await openApp(tester);
      const title = '待阅讲义';
      await tester.runAsync(
        () => scope!.library.material.create(
          title: title,
          kind: MaterialSourceKind.text,
        ),
      );
      await settle(tester);

      // 底栏放行预读后，隐藏的材料页签已经订阅并读到内容，没有停在骨架上。
      expect(find.text(title, skipOffstage: false), findsOneWidget);

      await openLibrary(tester);
      await tester.tap(find.text(recordsTabMaterials).hitTestable());
      await settle(tester);
      expect(find.text(title), findsOneWidget);
      expect(find.byType(ListSkeleton), findsNothing);

      // 页签常驻：切到题目再切回来，页面状态与材料行都还在。
      final pageState = tester.state(find.byType(RecordsPage));
      await tester.tap(find.text(recordsTabQuestions).hitTestable());
      await settle(tester);
      await tester.tap(find.text(recordsTabMaterials).hitTestable());
      await settle(tester);
      expect(tester.state(find.byType(RecordsPage)), same(pageState));
      expect(find.text(title), findsOneWidget);
      expect(find.byType(ListSkeleton), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('底栏图标位置固定，选中时主色切换并支持点按与拖动切栏', (tester) async {
    await openApp(tester);
    final bar = find.byType(ZhixinBottomBar);
    Finder icon(IconData data) =>
        find.descendant(of: bar, matching: find.byIcon(data));
    Color? iconColor(IconData data) => tester.widget<Icon>(icon(data)).color;

    final start = tester.getCenter(icon(FLucideIcons.sun));
    final targetIcon = icon(FLucideIcons.library);
    final targetRect = tester.getRect(targetIcon);
    final next = targetRect.center;
    expect(iconColor(FLucideIcons.sun), isNot(iconColor(FLucideIcons.library)));

    final gesture = await tester.startGesture(next);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final pressedRect = tester.getRect(targetIcon);
    expect(pressedRect.size, targetRect.size);
    expect(pressedRect.center, offsetMoreOrLessEquals(next));

    await gesture.up();
    await settle(tester);
    // 在“学习库”的位置松手之后切到第二栏；颜色互换，图标位置不动。
    expect(tester.widget<ZhixinBottomBar>(bar).index, 1);
    expect(iconColor(FLucideIcons.library), isNot(iconColor(FLucideIcons.sun)));
    expect(
      tester.getCenter(icon(FLucideIcons.library)),
      offsetMoreOrLessEquals(next),
    );

    await tester.tap(icon(FLucideIcons.sun));
    await settle(tester);
    expect(tester.widget<ZhixinBottomBar>(bar).index, 0);
    expect(
      iconColor(FLucideIcons.sun),
      isNot(iconColor(FLucideIcons.library)),
      reason: '切回今天之后这一栏换成选中色',
    );
    expect(
      tester.getCenter(icon(FLucideIcons.sun)),
      offsetMoreOrLessEquals(start),
    );
  });

  testWidgets('页面里左右划动不切底栏，切栏只走底栏', (tester) async {
    await openApp(tester);

    ZhixinBottomBar bar() =>
        tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar));

    /// 在页面中部横向甩一下：列表行有自己的左右滑动作，页面栈不再接横拖。
    Future<void> swipe(double dx) async {
      await tester.flingFrom(const Offset(195, 360), Offset(dx, 0), 1200);
      await settle(tester);
    }

    expect(bar().index, 0);
    await swipe(-240);
    expect(bar().index, 0);
    await swipe(240);
    expect(bar().index, 0);
    expect(find.byType(NowPage), findsOneWidget);
    expect(find.byType(RecordsPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏、放大文字下核心页面没有布局溢出', (tester) async {
    await openApp(tester, size: const Size(320, 700));
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final goalId = (await tester.runAsync(() async {
      final goal = await scope!.testing.tasks.createGoal(title: '窄屏目标');
      await scope!.testing.tasks.createItem(
        title: '整理第三章笔记',
        goalId: goal,
        estimatedMinutes: 30,
        dueAt: DateTime.now().add(const Duration(days: 1)),
      );
      await scope!.chat.learning.capture(stem: '窄屏里的一道题');
      return goal;
    }))!;
    await settle(tester);

    await openLibrary(tester);
    expect(tester.takeException(), isNull);
    await openTab(tester, RecordsTab.materials);
    expect(tester.takeException(), isNull);
    await openTab(tester, RecordsTab.discussions);
    expect(tester.takeException(), isNull);
    await openTab(tester, RecordsTab.questions);
    expect(tester.takeException(), isNull);

    // 目标页在最窄屏与放大文字下不溢出。
    await tester.longPress(find.byKey(ValueKey('records-goal-chip-$goalId')));
    await settle(tester);
    expect(find.byType(GoalPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);

    // 全部事项页同样不溢出。
    await tester.tap(bottomTab(tabNow));
    await settle(tester);
    final all = find.byKey(const ValueKey('now-all-items'));
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    await tester.tap(all);
    await settle(tester);
    expect(find.byType(AllItemsPage), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 返回今天并弹出键盘：页面与输入区照常排布。
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    await tester.tap(bottomTab(tabNow));
    await settle(tester);
    await tester.tap(editableFields().first);
    await settle(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘弹出时首页只缩小一次，输入区完整显示在键盘上方', (tester) async {
    const keyboard = 364.0;
    const screenHeight = 924.0;
    await openApp(tester, size: const Size(424, screenHeight));
    // 输入文字让右侧从相机切换为发送按钮。
    await tester.enterText(editableFields().first, '测一下键盘');
    tester.testTextInput.hide();
    await settle(tester);
    expect(
      MediaQuery.paddingOf(
        tester.element(find.byKey(const PageStorageKey('now-scroll'))),
      ).bottom,
      ZhixinBottomBar.clearance,
    );
    await tester.tap(editableFields().first);
    await settle(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();

    expect(
      MediaQuery.paddingOf(
        tester.element(find.byKey(const PageStorageKey('now-scroll'))),
      ).bottom,
      0.0,
    );

    // 外层的底栏骨架让出一次键盘高度之后，页面高度是屏幕减一次键盘。
    final page = tester.getRect(find.byType(NowPage));
    expect(page.height, closeTo(screenHeight - keyboard, 1));
    // 页面自己的骨架不再让一次：滚动区域充满页面高度以穿过悬浮顶栏，首个内容仍落于顶栏下方。
    final header = tester.getSize(find.byType(NowHeader));
    final scroll = tester.getRect(
      find.byKey(const PageStorageKey('now-scroll')),
    );
    expect(scroll.height, closeTo(page.height, 1));
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('now-greeting'))).dy,
      greaterThanOrEqualTo(page.top + header.height),
    );
    // 悬浮输入区与发送按钮贴在键盘上方，落在当前页面之内，没有被裁掉。
    final composer = tester.getRect(find.byType(ComposerFrame));
    expect(composer.top, greaterThanOrEqualTo(page.top + header.height));
    expect(composer.bottom, lessThanOrEqualTo(page.bottom));
    final send = tester.getRect(find.bySemanticsLabel('发送'));
    expect(send.bottom, lessThanOrEqualTo(scroll.bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘起落的过程中页面与底栏不逐帧重建，只有内容区让位', (tester) async {
    const screenHeight = 924.0;
    await openApp(tester, size: const Size(424, screenHeight));
    final barRect = tester.getRect(find.byType(ZhixinBottomBar));
    final pageElement = tester.element(find.byType(NowPage));

    // 记下每一帧重建过的元素，用来确认键盘动画没带着页面与底栏一起重建。
    final rebuilt = <Element>[];
    debugOnRebuildDirtyWidget = (element, _) => rebuilt.add(element);
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    addTearDown(tester.view.resetViewInsets);

    // 键盘弹起的第一帧换一次底部内边距，页面按新的内边距重建这一次。
    tester.view.viewInsets = const FakeViewPadding(bottom: 120);
    await tester.pump();

    // 之后每一帧只有让位在变：页面与底栏都不重建，底栏位置不动。
    for (final height in const [240.0, 360.0, 364.0]) {
      rebuilt.clear();
      tester.view.viewInsets = FakeViewPadding(bottom: height);
      await tester.pump();
      expect(
        rebuilt.where((element) => element.widget is NowPage),
        isEmpty,
        reason: '键盘逐帧抬高时页面不重建，只重新布局',
      );
      expect(
        rebuilt.where((element) => element.widget is ZhixinBottomBar),
        isEmpty,
        reason: '键盘逐帧抬高时底栏不重建，位置按 viewPadding 算定',
      );
      expect(tester.getRect(find.byType(ZhixinBottomBar)), barRect);
      expect(
        tester.getSize(find.byType(NowPage)).height,
        closeTo(screenHeight - height, 1),
        reason: '内容区与键盘同一帧、按当帧高度让位',
      );
    }

    expect(tester.element(find.byType(NowPage)), same(pageElement));
    expect(tester.takeException(), isNull);
  });

  testWidgets('学习库题目行内筛选在真机宽度与放大文字下不溢出，点按进入题目页', (tester) async {
    await openApp(tester, size: const Size(363, 792));
    await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '求极限 lim sin3x/2x，x 趋于 0'),
    );
    await settle(tester);
    await openLibrary(tester);
    await openTab(tester, RecordsTab.questions);

    final row = find.text('求极限 lim sin3x/2x，x 趋于 0');
    expect(row, findsWidgets);
    await tester.tap(find.byKey(const ValueKey('records-filter-mastery')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-mastery-mastered')),
    );
    await settle(tester);
    expect(find.text('没有符合筛选的题目'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('records-filter-mastery')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-mastery-unmastered')),
    );
    await settle(tester);
    expect(find.text('求极限 lim sin3x/2x，x 趋于 0'), findsWidgets);

    await tester.tap(find.text('求极限 lim sin3x/2x，x 趋于 0').first);
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('提交作答'), findsOneWidget);
    expect(tester.takeException(), isNull);
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('HomeShell 切栏只更新 TabSlideStack 与底栏，不重建外层骨架与背景组', (tester) async {
    await openApp(tester);
    final scaffoldBefore = tester.widget<forui.FScaffold>(
      find.byType(forui.FScaffold).first,
    );
    final backdropBefore = tester.widget<BackdropGroup>(
      find.byType(BackdropGroup).first,
    );
    final scrollToTopBefore = tester.widget<ScrollToTopScope>(
      find.byType(ScrollToTopScope),
    );

    await openLibrary(tester);

    expect(
      tester.widget<forui.FScaffold>(find.byType(forui.FScaffold).first),
      same(scaffoldBefore),
    );
    expect(
      tester.widget<BackdropGroup>(find.byType(BackdropGroup).first),
      same(backdropBefore),
    );
    expect(
      tester.widget<ScrollToTopScope>(find.byType(ScrollToTopScope)),
      same(scrollToTopBefore),
    );
  });
}

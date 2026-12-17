import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/materials_list.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/now_widgets.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_composer.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';

import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  testWidgets('记录与安排的搜索与筛选入口在标题栏，创建动作在节标题右侧', (tester) async {
    await openApp(tester);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);

    final recordsSearch = find.byKey(const ValueKey('records-search-entry'));
    expect(recordsSearch, findsOneWidget);
    expect(
      find.descendant(of: find.byType(ZhixinHeader), matching: recordsSearch),
      findsOneWidget,
    );
    // 页签上方不再摆搜索框，搜索与筛选都收进标题栏的动作胶囊。
    expect(find.byType(forui.FTextField), findsNothing);
    expect(find.byKey(const ValueKey('records-filter-entry')), findsOneWidget);
    // 贴一道题是“题目与掌握度”页签的创建动作。
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    expect(find.widgetWithText(SectionLink, '贴一道题'), findsOneWidget);

    await tester.tap(find.text('安排').last);
    await settle(tester);

    final planSearch = find.byKey(const ValueKey('plan-search-entry'));
    expect(planSearch, findsOneWidget);
    expect(
      find.descendant(of: find.byType(ZhixinHeader), matching: planSearch),
      findsOneWidget,
    );
    // 安排页的筛选与记录页放在同一处：标题栏右侧的同一枚按钮，点开同一套面板。
    final planFilter = find.byKey(const ValueKey('plan-filter-entry'));
    expect(planFilter, findsOneWidget);
    expect(
      find.descendant(of: find.byType(ZhixinHeader), matching: planFilter),
      findsOneWidget,
    );
    expect(find.byType(forui.FTextField), findsNothing);
    expect(find.widgetWithText(SectionLink, '新建'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('材料从节标题导入，菜单里选粘贴原文打开导入框', (tester) async {
    await openApp(tester);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabMaterials).hitTestable());
    await settle(tester);

    await tester.tap(find.widgetWithText(SectionLink, '导入材料'));
    await settle(tester);
    expect(find.text('粘贴原文'), findsOneWidget);
    await tester.tap(find.text('粘贴原文'));
    await settle(tester);
    expect(find.text('材料名称'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页入口直达材料与系统学习，切换后保留未发送的问题', (tester) async {
    await openApp(tester);
    await preview(tester, 'now-empty');
    await tester.enterText(
      find
          .byWidgetPredicate(
            (widget) => widget is EditableText && !widget.readOnly,
          )
          .first,
      '保留这个问题',
    );
    tester.testTextInput.hide();
    await tester.tap(find.text('从材料开始学习'));
    await settle(tester);
    // 空库时标题栏与空态各有一个导入入口。
    expect(find.text('导入材料'), findsWidgets);
    expect(tester.takeException(), isNull);
    await preview(tester, 'records-materials');
    await tester.tap(find.text('现在').last);
    await settle(tester);
    expect(find.text('保留这个问题'), findsOneWidget);
    await preview(tester, 'now-typed');
    await tester.tap(find.text('查看学习安排').first);
    await settle(tester);
    expect(find.text('还没有学习事项'), findsOneWidget);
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
      await tester.tap(find.text(tabLearning).last);
      await settle(tester);

      final tab = find.text(recordsTabMaterials);
      final materials = find.byType(MaterialList);
      final skeleton = find.descendant(
        of: materials,
        matching: find.byType(ListSkeleton),
      );
      final importButton = find.widgetWithText(SectionLink, '导入材料');
      await tester.tap(tab.hitTestable());
      await tester.runAsync(() async {
        await tester.pump();
        // 等数据库读取结束，保持页签动画的测试时钟停在起点。
        await scope!.testing.gate.exclusive(() async {});
      });
      // 材料页签在底栏预读时已经建好并读完，第一次打开不再摆骨架，按钮可用。
      expect(skeleton, findsNothing);
      expect(find.text(title), findsOneWidget);
      expect(tester.widget<SectionLink>(importButton).onPressed, isNotNull);
      final headingPosition = tester.getTopLeft(importButton);
      final transition = TabTransition.maybeOf(tester.element(materials))!;
      expect(
        transition.status,
        reduceMotion ? AnimationStatus.completed : AnimationStatus.forward,
      );

      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      if (!reduceMotion) {
        await tester.pump(const Duration(milliseconds: 80));
        expect(skeleton, findsNothing);
        expect(find.text(title), findsOneWidget);
        await tester.pump(const ZhixinMotion().standard);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      await tester.pump();
      expect(skeleton, findsNothing);
      expect(transition.status, AnimationStatus.completed);
      expect(find.text(title), findsOneWidget);
      expect(tester.widget<SectionLink>(importButton).onPressed, isNotNull);
      if (reduceMotion) {
        expect(tester.getTopLeft(importButton), headingPosition);
      }

      final materialsState = tester.state<MaterialListState>(materials);
      await tester.tap(find.text(recordsTabAll));
      await tester.pumpAndSettle();
      await tester.tap(tab.hitTestable());
      await tester.pumpAndSettle();
      expect(tester.state<MaterialListState>(materials), same(materialsState));
      expect(skeleton, findsNothing);
      expect(find.text(title), findsOneWidget);
    });
  }

  testWidgets('底栏按下时图标位置固定，选中时主色切换且支持拖动滑动胶囊切栏', (tester) async {
    await openApp(tester);
    final bar = find.byType(ZhixinBottomBar);
    Finder icon(IconData data) =>
        find.descendant(of: bar, matching: find.byIcon(data));
    Color? iconColor(IconData data) => tester.widget<Icon>(icon(data)).color;

    final start = tester.getCenter(icon(FLucideIcons.house));
    final targetIcon = icon(FLucideIcons.history);
    final iconRect = tester.getRect(targetIcon);
    final next = iconRect.center;
    expect(
      iconColor(FLucideIcons.house),
      isNot(iconColor(FLucideIcons.history)),
    );

    final gesture = await tester.startGesture(next);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final pressedRect = tester.getRect(targetIcon);
    expect(pressedRect.size, iconRect.size);
    expect(pressedRect.center, offsetMoreOrLessEquals(next));

    await gesture.up();
    await settle(tester);
    // 切过去之后颜色互换，图标位置不动。直接点这一栏也能切，不靠滑动手势。
    await tester.tap(targetIcon);
    await settle(tester);
    expect(
      iconColor(FLucideIcons.history),
      isNot(iconColor(FLucideIcons.house)),
      reason: '切换之后这一栏换成选中色，原来那一栏回到次要文字色',
    );
    expect(
      tester.getCenter(icon(FLucideIcons.house)),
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
  testWidgets('窄屏、放大文字与键盘下核心页面没有布局溢出', (tester) async {
    await openApp(tester, size: const Size(320, 700));
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('安排').last);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '整理第三章笔记',
        estimatedMinutes: 30,
      ),
    );
    await settle(tester);
    await tester.tap(find.text('整理第三章笔记').hitTestable());
    await settle(tester);
    expect(find.text('完成事项'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('完成事项').hitTestable());
    await settle(tester);
    await tester.tap(find.text('现在').last);
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('发送'));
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

  testWidgets('学习中操作条在真机宽度与放大文字下不溢出', (tester) async {
    await openApp(tester, size: const Size(363, 792));
    await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '求极限 lim sin3x/2x，x 趋于 0'),
    );
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    // 独立题目在“题目与掌握度”页签里。
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    final record = find.widgetWithText(GroupRow, '求极限 lim sin3x/2x，x 趋于 0');
    expect(record, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('records-filter-entry')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-mastery-mastered')),
    );
    await settle(tester);
    expect(find.textContaining('当前筛选：掌握度：'), findsOneWidget);
    expect(record, findsNothing);
    await tester.tap(find.byKey(const ValueKey('records-filter-entry')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-mastery-unmastered')),
    );
    await settle(tester);
    expect(record, findsOneWidget);
    await tester.tap(find.text('求极限 lim sin3x/2x，x 趋于 0'));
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

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);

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

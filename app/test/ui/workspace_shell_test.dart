import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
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

import '../support/ui_harness.dart' show waitFor;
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

  testWidgets('底栏三栏：对话、学习库与我的；学习库默认讨论页签，右侧查找与新增', (tester) async {
    await openApp(tester);

    final bar = find.byType(ZhixinBottomBar);
    expect(bar, findsOneWidget);
    expect(bottomTab(tabDialogue), findsOneWidget);
    expect(bottomTab(tabLearning), findsOneWidget);
    expect(bottomTab(tabMine), findsOneWidget);
    expect(bottomTab('安排'), findsNothing);
    expect(bottomTab('现在'), findsNothing);
    expect(tester.widget<ZhixinBottomBar>(bar).index, 0);
    expect(find.byType(NowPage), findsOneWidget);

    await openLibrary(tester);
    expect(tester.widget<ZhixinBottomBar>(bar).index, 1);
    expect(find.byType(RecordsPage), findsOneWidget);
    // 标题是“学习库”，默认讨论页签。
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
      RecordsTab.discussions,
    );
    expect(find.text(emptyDiscussions), findsOneWidget);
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
    // 空库可以新建标签，不显示没有可选项的“全部标签”。
    expect(find.byKey(const ValueKey('records-goal-chip-all')), findsNothing);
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

    // 讨论页签有自己的空态，新增切回对话页提问。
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

  testWidgets('查找页取消时键盘尚未收起，首页输入框始终停在原位', (tester) async {
    await openApp(tester, size: const Size(360, 800));
    addTearDown(tester.view.resetViewInsets);
    await settle(tester);
    final input = find.byKey(const ValueKey('now-composer-input'));
    final before = tester.getRect(input);
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    expect(find.byKey(const ValueKey('all-search-field')), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 310);
    await settle(tester);
    await tester.tap(find.text('取消'));
    for (final height in [310.0, 280.0, 190.0, 80.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: height);
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.getRect(input), before);
    }
    await settle(tester);
    expect(tester.getRect(input), before);
    // 真正从首页开始输入时仍须紧贴键盘。
    await tester.tap(input);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await settle(tester);
    expect(tester.getRect(input).bottom, lessThanOrEqualTo(500));
  });

  testWidgets('收起键盘后新建待办或查找，返回首页保留草稿和光标且不再唤起输入法', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: const Size(320, 568));

    final field = find.descendant(
      of: find.byKey(const ValueKey('now-composer-input')),
      matching: editableFields(),
    );
    const cursor = TextSelection.collapsed(offset: 2);
    await tester.enterText(field, 'Draft');
    final editor = tester.widget<EditableText>(field);
    editor.controller.selection = cursor;
    tester.testTextInput.hide();
    await settle(tester);
    expect(editor.focusNode.hasFocus, isTrue);

    void expectDraft({bool editing = false}) {
      final current = tester.widget<EditableText>(field);
      expect(current.controller, same(editor.controller));
      expect(current.controller.text, 'Draft');
      expect(current.controller.selection, cursor);
      expect(current.focusNode.hasFocus, editing);
      expect(tester.testTextInput.isVisible, editing);
    }

    await tester.tap(find.byKey(const ValueKey('bottom-bar-create')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('quick-create-todo')));
    await settle(tester);
    await tester.enterText(editableFields().last, 'PlanB');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitFor(tester, find.text('已添加待办'));
    await settle(tester);
    expect(find.text('PlanB'), findsOneWidget);
    expectDraft();

    // 提问入口能主动恢复编辑，查找直接返回时不应再恢复。
    final ask = find.byKey(const ValueKey('now-guide-ask'));
    await tester.tap(ask);
    await settle(tester);
    expectDraft(editing: true);
    tester.testTextInput.hide();
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    expect(find.byKey(const ValueKey('all-search-field')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expectDraft();

    await tester.tap(ask);
    await settle(tester);
    tester.testTextInput.hide();
    await tester.tap(find.byKey(const ValueKey('now-todo-add')));
    await settle(tester);
    await tester.tap(find.text('取消'));
    await settle(tester);
    expectDraft();
    expect(tester.takeException(), isNull);
  });

  testWidgets('空库从新建菜单记下第一条待办，在学习库保存或取消都保留原来的提问', (tester) async {
    await openApp(tester, size: const Size(360, 800));
    expect(find.byKey(const ValueKey('now-todo-add')), findsNothing);
    await tester.enterText(editableFields().first, '还没写完的提问');
    tester.testTextInput.hide();
    await settle(tester);
    await openLibrary(tester);

    Future<void> startTodo() async {
      await tester.tap(find.byKey(const ValueKey('bottom-bar-create')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('quick-create-todo')));
      await settle(tester);
      expect(find.text('待办名称'), findsOneWidget);
    }

    await startTodo();
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(await tester.runAsync(() => scope!.testing.tasks.items()), isEmpty);
    expect(find.byType(RecordsPage), findsOneWidget);

    await startTodo();
    await tester.enterText(editableFields().last, '周五核对实验记录');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitFor(tester, find.text('已添加待办'));
    await settle(tester);
    expect(find.byType(RecordsPage), findsOneWidget);
    await tester.tap(bottomTab(tabDialogue));
    await settle(tester);
    await waitFor(tester, find.text('周五核对实验记录'));
    expect(find.text('还没写完的提问'), findsOneWidget);
    expect(find.byKey(const ValueKey('now-recent-section')), findsNothing);
    final saved = await tester.runAsync(() => scope!.testing.tasks.items());
    expect(saved!.single.startAt, isNull);
    expect(saved.single.questionId, isNull);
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
    expect(find.text('题干'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('贴一道题'), findsNothing);

    // 新建讨论：切回“对话”页提问，不再进入独立空讨论页。
    await openCreateMenu();
    await tester.tap(find.byKey(const ValueKey('quick-create-discussion')));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(
      tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar)).index,
      0,
      reason: '新建讨论切回对话页',
    );
    expect(find.byType(NowPage), findsOneWidget);
    expect(find.byKey(const ValueKey('now-composer-input')), findsOneWidget);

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

    // 空库首屏的“导入材料”走学习库的材料页签。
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
    expect(find.byKey(const ValueKey('material-import-paste')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text(emptyMaterials), findsOneWidget);

    await tester.tap(bottomTab(tabDialogue));
    await settle(tester);
    expect(find.text('保留这个问题'), findsOneWidget);
    expect(
      tester.widget<EditableText>(editableFields().first).focusNode.hasFocus,
      isFalse,
    );
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.takeException(), isNull);
  });

  for (final reduceMotion in [false, true]) {
    testWidgets('材料页签预读之后切过去补读一次显示内容（减少动态效果：$reduceMotion）', (tester) async {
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

      // 底栏放行预读后，隐藏的材料页签已经建好并读过一次；隐藏期间新增的
      // 材料只记失效，切过去补读一次后才显示。
      expect(find.text(title, skipOffstage: false), findsNothing);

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

    final start = tester.getCenter(icon(FLucideIcons.messageCircle));
    final targetIcon = icon(FLucideIcons.library);
    final targetRect = tester.getRect(targetIcon);
    final next = targetRect.center;
    expect(
      iconColor(FLucideIcons.messageCircle),
      isNot(iconColor(FLucideIcons.library)),
    );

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
    expect(
      iconColor(FLucideIcons.library),
      isNot(iconColor(FLucideIcons.messageCircle)),
    );
    expect(
      tester.getCenter(icon(FLucideIcons.library)),
      offsetMoreOrLessEquals(next),
    );

    await tester.tap(icon(FLucideIcons.messageCircle));
    await settle(tester);
    expect(tester.widget<ZhixinBottomBar>(bar).index, 0);
    expect(
      iconColor(FLucideIcons.messageCircle),
      isNot(iconColor(FLucideIcons.library)),
      reason: '切回对话之后这一栏换成选中色',
    );
    expect(
      tester.getCenter(icon(FLucideIcons.messageCircle)),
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
        startAt: DateTime.now().add(const Duration(days: 1)),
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

    // 目标操作面板在最窄屏与放大文字下不溢出。
    await tester.longPress(find.byKey(ValueKey('records-goal-chip-$goalId')));
    await settle(tester);
    expect(find.text('修改标签'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await settle(tester);

    // 返回对话首屏并弹出键盘：页面与输入区照常排布。
    await tester.tap(bottomTab(tabDialogue));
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
    // 列表只使用顶栏与输入区之间的空间，首个内容落于顶栏下方。
    final header = tester.getSize(find.byType(DialogueHeader));
    final scroll = tester.getRect(
      find.byKey(const PageStorageKey('now-scroll')),
    );
    expect(scroll.top, greaterThanOrEqualTo(page.top + header.height));
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('now-greeting'))).dy,
      greaterThanOrEqualTo(page.top + header.height),
    );
    // 悬浮输入区与发送按钮贴在键盘上方，落在当前页面之内，没有被裁掉。
    final composer = tester.getRect(find.byType(ComposerFrame));
    expect(composer.top, greaterThanOrEqualTo(page.top + header.height));
    expect(scroll.bottom, lessThanOrEqualTo(composer.top));
    expect(composer.bottom, lessThanOrEqualTo(page.bottom));
    final send = tester.getRect(find.bySemanticsLabel('发送'));
    expect(send.top, greaterThanOrEqualTo(composer.top));
    expect(send.bottom, lessThanOrEqualTo(composer.bottom));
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
    expect(row, findsNothing, reason: '新题未评价，不能计入未掌握');
    await tester.tap(find.byKey(const ValueKey('records-filter-mastery')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-mastery-unrated')),
    );
    await settle(tester);
    expect(row, findsWidgets);

    await tester.tap(row.first);
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('添加作答'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('learning-verdict-correct')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('learning-verdict-wrong')),
      findsOneWidget,
    );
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

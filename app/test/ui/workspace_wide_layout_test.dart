import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/motion.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/design/zhixin_side_rail.dart';
import 'package:zhixin/ui/design/zhixin_segmented.dart';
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
import '../support/counting_animation.dart';
import 'workspace_support.dart';

/// 平板与横屏（界面重设计方案第 6 节）：左侧竖排导航、学习库左右分栏、题目页
/// 两栏，以及分屏变窄时退回单栏。
void main() {
  registerWorkspaceTests();

  const tablet = Size(1180, 820);
  const phone = Size(390, 844);

  Finder inPane(Finder finder) =>
      find.descendant(of: find.byType(LibraryDetailPane), matching: finder);

  /// 学习库顶部的页签分段；正文里的同名文字不算。
  Finder libraryTab(String label) => find.descendant(
    of: find.byType(ZhixinSegmented<RecordsTab>),
    matching: find.text(label),
  );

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

  /// 首屏放一条待办和一条最近讨论：两栏、单栏与矮窗口都靠这两节判断。
  Future<void> seedHome(WidgetTester tester) async {
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(title: '整理第三章');
      final id = await scope!.chat.discussion.createConversation(
        title: '泰勒展开的余项',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '余项怎么估？',
      );
    });
    await settle(tester);
    await pumpUntil(tester, find.byKey(const ValueKey('now-recent-section')));
  }

  testWidgets('平板横屏对话首屏分栏，窄屏恢复单栏', (tester) async {
    await openApp(tester, size: tablet);
    await seedHome(tester);

    final left = find.byKey(const ValueKey('now-column-left'));
    final right = find.byKey(const ValueKey('now-column-right'));
    final todo = find.byKey(const ValueKey('now-todo-section'));
    final recent = find.byKey(const ValueKey('now-recent-section'));
    expect(find.descendant(of: left, matching: todo), findsOneWidget);
    expect(find.descendant(of: right, matching: recent), findsOneWidget);
    expect(tester.getRect(left).right, lessThan(tester.getRect(right).left));
    expect(
      find.byKey(const ValueKey('now-todo-add')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await resize(tester, phone);
    expect(right, findsNothing);
    expect(todo, findsOneWidget);
    expect(recent, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final landscape in [true, false]) {
    testWidgets('${landscape ? "横屏" : "上半屏"}待办与最近讨论可滚到输入区上方', (tester) async {
      await openApp(tester, size: phone);
      await seedHome(tester);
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
      final todo = find.text('整理第三章');
      expect(
        viewport.top,
        greaterThanOrEqualTo(
          tester.getRect(find.byType(DialogueHeader)).bottom,
        ),
      );
      expect(viewport.bottom, lessThanOrEqualTo(note.top));
      expect(note.bottom, lessThanOrEqualTo(composer.top));
      if (landscape) {
        final rail = tester.getRect(find.byType(ZhixinSideRail));
        expect(viewport.left, greaterThan(rail.right));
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
        expect(target.hitTestable(), findsWidgets);
      }

      await reveal(todo);
      await reveal(find.text('泰勒展开的余项'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('常规手机滚动长待办时，列表不穿过顶栏、登录提示与输入区', (tester) async {
    setSafeArea(tester, const FakeViewPadding(top: 64, bottom: 24));
    await openApp(tester, size: const Size(360, 800));
    await tester.runAsync(() async {
      for (var i = 0; i < 12; i++) {
        await scope!.testing.tasks.createItem(title: '核对第 ${i + 1} 题的计算过程');
      }
    });
    await seedHome(tester);
    final scroll = find.byKey(const PageStorageKey('now-scroll'));
    final position = tester
        .widget<CustomScrollView>(scroll)
        .controller!
        .position;
    final note = find.byKey(const ValueKey('now-signed-out-note'));
    final all = find.byKey(const ValueKey('now-recent-all'));
    expect(position.maxScrollExtent, greaterThan(0));
    for (final fraction in [0.0, 0.5, 1.0]) {
      position.jumpTo(position.maxScrollExtent * fraction);
      await settle(tester);
      final viewport = tester.getRect(scroll);
      expect(
        viewport.top,
        greaterThanOrEqualTo(
          tester.getRect(find.byType(DialogueHeader)).bottom,
        ),
      );
      expect(viewport.bottom, lessThanOrEqualTo(tester.getRect(note).top));
      expect(
        tester.getRect(note).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(NowComposerBar)).top),
      );
      expect(
        tester.getRect(find.byType(NowComposerBar)).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(ZhixinBottomBar)).top),
      );
    }
    expect(all.hitTestable(), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const ValueKey('now-recent-section'))).bottom,
      lessThanOrEqualTo(tester.getRect(scroll).bottom),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('上半屏跨越可用高度边界时首屏可滚到底，键盘上方仍能发送', (tester) async {
    setSafeArea(tester, const FakeViewPadding(top: 40, bottom: 16));
    await openApp(tester, size: const Size(390, 479));
    await seedHome(tester);
    addTearDown(tester.view.resetViewInsets);
    final scroll = find.byKey(const PageStorageKey('now-scroll'));
    final todo = find.byKey(const ValueKey('now-todo-section'));
    final composer = find.byType(NowComposerBar);
    for (final height in [479.0, 480.0, 481.0, 591.0, 592.0, 593.0, 479.0]) {
      await resize(tester, Size(390, height));
      final viewport = tester.getRect(scroll);
      final headerBottom = tester.getRect(find.byType(DialogueHeader)).bottom;
      final noteTop = tester
          .getRect(find.byKey(const ValueKey('now-signed-out-note')))
          .top;
      expect(viewport.top, greaterThanOrEqualTo(headerBottom));
      expect(viewport.bottom, lessThanOrEqualTo(noteTop));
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
      await Scrollable.ensureVisible(tester.element(todo), alignment: 0.5);
      await settle(tester);
      expect(tester.getRect(todo).top, greaterThanOrEqualTo(headerBottom));
      expect(tester.getRect(todo).bottom, lessThanOrEqualTo(noteTop));
      await tester.enterText(editableFields().first, '边界输入');
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await settle(tester);
      expect(find.byKey(const ValueKey('now-signed-out-note')), findsNothing);
      final send = find.byKey(const ValueKey('now-composer-send'));
      expect(send.hitTestable(), findsOneWidget);
      expect(tester.getRect(composer).bottom, lessThanOrEqualTo(height - 260));
      expect(
        tester.getRect(scroll).bottom,
        lessThanOrEqualTo(tester.getRect(composer).top),
      );
      expect(tester.getRect(composer).top, greaterThanOrEqualTo(headerBottom));
      tester.view.resetViewInsets();
      tester.testTextInput.hide();
      await settle(tester);
      expect(find.text('边界输入'), findsOneWidget);
      expect(find.byKey(const ValueKey('now-signed-out-note')), findsOneWidget);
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
    final create = find.byKey(const ValueKey('side-rail-create'));
    await tester.ensureVisible(create);
    await settle(tester);
    expect(tester.getRect(create).bottom, lessThanOrEqualTo(150));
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

  testWidgets('自由窗口缩到提示宽度再拉宽，保留工作区与未发送的提问', (tester) async {
    await openApp(tester);
    await tester.enterText(editableFields().first, '还没写完的提问');
    await tester.pump();
    tester.view.physicalSize = const Size(220, 363);
    await tester.pumpAndSettle();
    expect(find.text('窗口太窄'), findsOneWidget);
    expect(find.byType(ZhixinBottomBar), findsNothing);
    expect(scope!.mounted, isTrue);

    await resize(tester, phone);
    expect(find.text('还没写完的提问'), findsOneWidget);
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
    final todo = find.byKey(const ValueKey('quick-create-todo'));
    await tester.ensureVisible(todo);
    await settle(tester);
    await tester.tap(todo);
    await settle(tester);
    expect(find.text('待办名称'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('窄横屏放大字号后，三张空卡片都完整位于列表可视区内', (tester) async {
    setSafeArea(tester, const FakeViewPadding(left: 36, top: 24, bottom: 24));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: phone);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    for (final (size, scale) in [
      (const Size(700, 300), 1.3),
      (const Size(640, 320), 1.6),
      (const Size(720, 360), 1.0),
    ]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await resize(tester, size);
      for (final (tab, label) in [
        (recordsTabDiscussions, '去对话提问'),
        (recordsTabMaterials, '导入材料'),
        (recordsTabQuestions, '贴一道题'),
      ]) {
        await tester.tap(libraryTab(tab));
        await settle(tester);
        final card = find.byType(EmptyCard);
        final viewport = find
            .ancestor(of: card, matching: find.byType(SingleChildScrollView))
            .first;
        final bounds = tester.getRect(card);
        final visible = tester.getRect(viewport);
        expect(bounds.top, greaterThanOrEqualTo(visible.top));
        expect(
          bounds.bottom,
          lessThanOrEqualTo(visible.bottom + 0.01),
          reason: '$size $tab',
        );
        expect(
          bounds.bottom,
          lessThanOrEqualTo(tester.getRect(find.byType(ZhixinBottomBar)).top),
        );
        expect(
          find.descendant(of: card, matching: find.text(label)).hitTestable(),
          findsOneWidget,
        );
        expect(tester.widget<EmptyCard>(card).description, isNull);
        expect(
          find.descendant(of: card, matching: find.text('')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('横屏学习库三种空卡片的操作首屏可点，避开底部手势区', (tester) async {
    setSafeArea(tester, const FakeViewPadding(left: 36, top: 24, bottom: 24));
    await openApp(tester, size: const Size(844, 360));
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);
    for (final (tab, label) in [
      (recordsTabDiscussions, '去对话提问'),
      (recordsTabMaterials, '导入材料'),
      (recordsTabQuestions, '贴一道题'),
    ]) {
      await tester.tap(libraryTab(tab));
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

  testWidgets('平板空库的三个页签单栏居中，出现内容后才显示详情栏', (tester) async {
    await openApp(tester, size: tablet);
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);

    for (final (tab, label) in [
      (recordsTabDiscussions, '去对话提问'),
      (recordsTabMaterials, '导入材料'),
      (recordsTabQuestions, '贴一道题'),
    ]) {
      await tester.tap(libraryTab(tab));
      await settle(tester);
      final card = find.byType(EmptyCard);
      expect(find.byType(LibraryDetailPane), findsNothing);
      expect(
        tester.getCenter(card).dx,
        closeTo(tester.getCenter(find.byType(RecordsPage)).dx, 1),
      );
      expect(
        find.descendant(of: card, matching: find.text(label)).hitTestable(),
        findsOneWidget,
      );
      await preview(tester, 'wide-empty-$tab');
    }

    await tester.runAsync(() => scope!.chat.learning.capture(stem: '平板上的第一题'));
    await pumpUntil(tester, find.text('平板上的第一题'));
    await settle(tester);
    expect(inPane(find.byKey(const ValueKey('library-pane-empty'))), findsOne);
    await tester.tap(find.text('平板上的第一题').first);
    await pumpUntil(tester, inPane(find.byType(LearningPage)));
    await settle(tester);
    await tester.tap(libraryTab(recordsTabMaterials));
    await settle(tester);
    expect(inPane(find.byType(LearningPage)), findsOneWidget);
    expect(find.text(emptyMaterials), findsOneWidget);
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
    expect(find.byType(LibraryDetailPane), findsNothing);

    // 学习库默认落在讨论页签，先切到题目页签再点题目。
    await tester.tap(libraryTab(recordsTabQuestions));
    await settle(tester);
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
    // 学习库默认落在讨论页签，先切到题目页签再点题目。
    await tester.tap(libraryTab(recordsTabQuestions));
    await settle(tester);
    await tester.tap(find.text('计算定积分 ∫0^1 x dx').first);
    await pumpUntil(tester, inPane(find.byType(LearningPage)));
    await settle(tester);

    await resize(tester, phone);
    await pumpUntil(tester, find.byType(LearningPage));
    await settle(tester);
    expect(find.byType(ZhixinBottomBar), findsNothing);
    expect(tester.getSize(find.byType(LearningPage)).width, phone.width);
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

  for (final redo in [false, true]) {
    for (final saved in [false, true]) {
      final entry = redo ? '重做' : '普通作答';
      final timing = saved ? '自动保存后' : '自动保存前';
      testWidgets('右栏$entry在$timing缩窄，整页保留完整的多行作答', (tester) async {
        await openApp(tester, size: tablet);
        const stem = '计算定积分 ∫0^1 x dx';
        final id = (await tester.runAsync(() async {
          final service = scope!.chat.learning;
          final id = await service.capture(stem: stem);
          final attempt = await service.openAttempt(id);
          await service.submit(
            attemptId: attempt.id,
            answerText: '0',
            isCorrect: false,
          );
          return id;
        }))!;
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('side-rail-1')));
        await settle(tester);
        await tester.tap(libraryTab(recordsTabQuestions));
        await settle(tester);
        final row = find.text(stem).first;
        if (redo) {
          await tester.longPress(row);
          await tester.pumpAndSettle();
          await tester.tap(find.text('重做'));
        } else {
          await tester.tap(row);
        }
        Finder field(String key) => find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: editableFields(),
        );
        final answer = field('learning-answer-draft');
        final toggle = find.byKey(const ValueKey('learning-answer-toggle'));
        await pumpUntil(tester, inPane(toggle));
        await settle(tester);
        await tester.tap(toggle);
        await tester.pump();
        const draft = '先求原函数，代入上下限\n结果等于 1/2';
        await tester.enterText(answer, draft);
        await tester.pump();
        if (saved) {
          await pumpUntil(tester, find.text('已自动保存'));
        } else {
          expect(find.text('保存中…'), findsOneWidget);
        }
        final before = (await tester.runAsync(
          () => scope!.testing.attempts.forQuestion(id),
        ))!.where((attempt) => attempt.isOpen).firstOrNull;
        if (saved) expect(before?.answerText, draft);
        if (redo) expect(before, isNotNull);

        await resize(tester, phone);
        await pumpUntil(tester, answer);
        expect(find.byType(ZhixinBottomBar), findsNothing);
        expect(tester.getSize(find.byType(LearningPage)).width, phone.width);
        expect(tester.widget<EditableText>(answer).controller.text, draft);
        expect(field('learning-solution-draft'), findsNothing);
        await pumpUntil(tester, find.text('已自动保存'));
        await settle(tester);
        final attempts = (await tester.runAsync(
          () => scope!.testing.attempts.forQuestion(id),
        ))!;
        expect(attempts.where((a) => a.submitted).single.answerText, '0');
        final open = attempts.where((a) => a.isOpen).single;
        if (before != null) expect(open.id, before.id);
        expect(open.answerText, draft);
        expect(open.approach, isEmpty);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('材料追问在分屏缩窄和恢复时保留输入、选区与焦点，返回后可换材料', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: tablet);
    await tester.runAsync(() async {
      final material = scope!.library.material;
      for (final title in ['高等数学讲义', '微积分笔记']) {
        final id = await material.create(title: title);
        await material.addPage(materialId: id, pageNo: 1, content: '余项的估计方法');
      }
    });
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);
    await tester.tap(libraryTab(recordsTabMaterials));
    await settle(tester);
    await tester.tap(find.text('高等数学讲义'));
    await pumpUntil(tester, find.text('就这一页提问'));
    await settle(tester);
    final route = ModalRoute.of(
      tester.element(find.byType(MaterialDetailPage)),
    )!;
    expect(route.transitionDuration, Duration.zero);
    expect(find.bySemanticsLabel('关闭'), findsWidgets);
    await tester.tap(find.text('就这一页提问'));
    await settle(tester);
    final field = find.descendant(
      of: find.byKey(const ValueKey('material-ask-panel')),
      matching: find.byType(EditableText),
    );
    const draft = '拉格朗日余项里的 ξ 怎么取？';
    await tester.enterText(field, draft);
    const range = TextSelection(baseOffset: 4, extentOffset: 6);
    tester.widget<EditableText>(field).controller.selection = range;
    addTearDown(tester.view.resetViewInsets);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pump();
    for (final size in [phone, tablet]) {
      await resize(tester, size);
      expect(field, findsOneWidget);
      final input = tester.widget<EditableText>(field);
      expect(input.controller.text, draft);
      expect(input.controller.selection, range);
      expect(input.focusNode.hasFocus, isTrue);
      expect(
        tester.getRect(field).bottom,
        lessThanOrEqualTo(size.height - 280),
      );
      expect(find.byType(ZhixinBottomBar), findsNothing);
      expect(find.byType(ZhixinSideRail), findsNothing);
      expect(find.bySemanticsLabel('返回'), findsWidgets);
      expect(find.bySemanticsLabel(RegExp('微积分笔记')), findsNothing);
    }
    tester.view.resetViewInsets();
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(MaterialDetailPage), findsNothing);
    expect(find.byType(ZhixinSideRail), findsOneWidget);
    await tester.tap(find.text('微积分笔记'));
    await pumpUntil(tester, inPane(find.byType(MaterialDetailPage)));
    expect(find.text(draft), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('订正中收窄后系统返回先回到原作答，再回到题目列表', (tester) async {
    await openApp(tester, size: tablet);
    const stem = '求函数在原点的导数';
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: stem),
    ))!;
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);
    await tester.tap(libraryTab(recordsTabQuestions));
    await settle(tester);
    await tester.tap(find.text(stem));
    final toggle = find.byKey(const ValueKey('learning-answer-toggle'));
    await pumpUntil(tester, inPane(toggle));
    await settle(tester);
    await tester.tap(toggle);
    await settle(tester);
    final field = find.descendant(
      of: find.byKey(const ValueKey('learning-answer-draft')),
      matching: editableFields(),
    );
    const draft = '先写出差商';
    await tester.enterText(field, draft);
    await pumpUntil(tester, find.text('手动订正'));
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    final confirm = find.byKey(const ValueKey('learning-confirm-button'));
    await pumpUntil(tester, confirm);
    await resize(tester, phone);
    expect(confirm, findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(confirm, findsNothing);
    expect(tester.widget<EditableText>(field).controller.text, draft);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(LearningPage), findsNothing);
    expect(
      find.byKey(const ValueKey('records-questions-list')),
      findsOneWidget,
    );
    expect(find.byType(ZhixinBottomBar), findsOneWidget);
    final attempts = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!;
    expect(attempts.single.isOpen, isTrue);
    expect(attempts.single.answerText, draft);
    expect(tester.takeException(), isNull);
  });

  testWidgets('后台学习库缩窄不影响首页，切回可从原讨论逐层返回题目和列表', (tester) async {
    await openApp(tester, size: tablet);
    const stem = '估计二阶余项';
    await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(
        title: '泰勒展开的余项',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '余项怎么估？',
      );
      await scope!.chat.learning.capture(stem: stem, conversationId: id);
    });
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);
    await tester.tap(libraryTab(recordsTabQuestions));
    await settle(tester);
    await tester.tap(find.text(stem));
    final origin = find.textContaining('来自讨论：泰勒展开的余项');
    await pumpUntil(tester, origin);
    await settle(tester);
    await tester.tap(origin);
    await pumpUntil(tester, inPane(find.byType(DiscussionPage)));
    await settle(tester);
    final home = ModalRoute.of(tester.element(find.byType(RecordsPage)))!;
    expect(home.popDisposition, RoutePopDisposition.doNotPop);
    const draft = '我只想知道这里为什么有界';
    await tester.enterText(inPane(editableFields()), draft);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('side-rail-0')));
    await settle(tester);
    await resize(tester, phone);
    expect(find.byType(NowComposerBar), findsOneWidget);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(home.popDisposition, RoutePopDisposition.bubble);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text(draft), findsOneWidget);
    expect(home.popDisposition, RoutePopDisposition.doNotPop);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(origin, findsOneWidget);
    expect(home.popDisposition, RoutePopDisposition.doNotPop);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(LearningPage), findsNothing);
    expect(find.text(stem), findsOneWidget);
    expect(find.byType(ZhixinBottomBar), findsOneWidget);
    expect(home.popDisposition, RoutePopDisposition.bubble);
    expect(tester.takeException(), isNull);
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
    // 学习库默认落在讨论页签，题目列表与页内筛选都在题目页签里。
    await tester.tap(libraryTab(recordsTabQuestions));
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
    expect(
      find.byKey(const ValueKey('records-filter-mastery-all')),
      findsOneWidget,
    );
    expect(find.text('全部掌握度'), findsOneWidget);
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

  test('右栏过渡曲线经 CurveTween 现推，反复构建不向路由动画登记监听', () {
    final parent = CountingAnimation();
    for (var i = 0; i < 300; i++) {
      paneFadeAnimation(parent);
    }
    expect(parent.statusListenerAdds, 0, reason: '派生动画不向父动画挂状态监听');
    expect(parent.listenerAdds, 0, reason: '派生动画不向父动画挂值监听');
    // 计数替身本身有效：挂一个监听就该记一次，上面的零才不是空断言。
    parent.addStatusListener((_) {});
    expect(parent.statusListenerAdds, 1, reason: '计数替身本身生效');
  });

  test('右栏过渡的淡入值与 进入曲线令牌逐点一致，进退两个方向相同', () {
    final parent = CountingAnimation();
    final fade = paneFadeAnimation(parent);
    for (final status in [AnimationStatus.forward, AnimationStatus.reverse]) {
      parent.status = status;
      for (final t in [0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0]) {
        parent.value = t;
        expect(
          fade.value,
          const ZhixinMotion().enter.transform(t),
          reason: '$status 行程 $t 处的淡入值应与 motion.enter 一致',
        );
      }
    }
  });
}

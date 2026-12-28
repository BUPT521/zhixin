import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/now_widgets.dart' show NowTodoRow;
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_composer.dart';
import 'package:zhixin/ui/design/zhixin_toast.dart';

import '../support/ui_harness.dart' show waitFor;
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  testWidgets('添加一页遇到已有页码时不覆盖，提示到详情更正', (tester) async {
    await openApp(tester);
    final materialId = await tester.runAsync(() async {
      final id = await scope!.library.material.create(title: '概率论讲义');
      await scope!.library.material.addPage(
        materialId: id,
        pageNo: 1,
        content: '已经校对过的原文',
      );
      return id;
    });
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabMaterials).hitTestable());
    await settle(tester);
    // 材料行的低频动作收在长按菜单里。
    final materialRow = find.byKey(ValueKey('material-row-$materialId'));
    await tester.ensureVisible(materialRow);
    await tester.longPress(materialRow);
    await settle(tester);
    await tester.tap(find.text('添加一页'));
    await settle(tester);

    final fields = find.descendant(
      of: find.byType(forui.FDialog),
      matching: editableFields(),
    );
    expect(fields, findsNWidgets(3));
    await tester.enterText(
      find.byKey(const ValueKey('material-input-page-number')),
      '1',
    );
    await tester.enterText(
      find.byKey(const ValueKey('material-input-content')),
      '后来粘贴的原文',
    );
    await tester.tap(find.text('保存').last);
    await settle(tester);
    expect(find.textContaining('第 1 页已有原文'), findsOneWidget);

    await tester.tap(find.text('取消').last);
    await settle(tester);
    final pages = await tester.runAsync(
      () => scope!.library.material.pages(materialId!),
    );
    expect(pages!.single.content, '已经校对过的原文');
    expect(tester.takeException(), isNull);
  });

  testWidgets('过期记忆单独标出且不参与回答上下文', (tester) async {
    await openApp(tester);
    // 先用记忆页的新增写一条语义记忆，再把有效期改到昨天，使它成为过期条目。
    await tester.runAsync(() async {
      await scope!.memory.edit.add(content: '本周只有半小时可用于复习');
      await updateRow(scope!.testing.db, 'memory', {
        'valid_until': DateTime.now()
            .subtract(const Duration(days: 1))
            .toIso8601String(),
      });
    });
    // 记忆从“我的”进入：首页不再放记忆入口。
    await openMineEntry(tester, '学习记忆');
    expect(find.text('过期记忆'), findsOneWidget);
    expect(find.text('本周只有半小时可用于复习'), findsOneWidget);
    final memories = await tester.runAsync(
      () async =>
          (await scope!.chat.context.load(const ContextRequest())).memories,
    );
    expect(
      memories!.any((memory) => memory.content == '本周只有半小时可用于复习'),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('贴一道题校验空内容，输入文字后可补充出处', (tester) async {
    await openApp(tester, size: const Size(363, 792));
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    // 空题库的题目页签里给“贴一道题”入口。
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '贴一道题'));
    await settle(tester);

    final dialog = find.byType(forui.FDialog);
    expect(dialog, findsOneWidget);
    // 保存按钮常亮；没有文字也没有图片时点按不关闭对话框，在字段下方说明原因。
    final empty = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '保存'),
    );
    expect(empty.onPress, isNotNull);
    await tester.tap(find.widgetWithText(forui.FButton, '保存'));
    await settle(tester);
    expect(find.text('填写题目文字或添加图片后保存。'), findsOneWidget);
    expect(find.byType(forui.FDialog), findsOneWidget);
    expect(find.text('出处（可选）'), findsNothing);

    await tester.enterText(
      find.descendant(of: dialog, matching: editableFields()).first,
      '求条件概率',
    );
    await settle(tester);
    await tester.tap(find.text('标题、出处和参考解法'));
    await settle(tester);
    expect(find.text('出处（可选）'), findsOneWidget);
    final filled = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '保存'),
    );
    expect(filled.onPress, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('对话首屏把未完成的待办放进待办区块', (tester) async {
    await openApp(tester, clock: () => DateTime(2026, 11, 10, 10));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '整理错题',
        startAt: DateTime(2026, 11, 12),
      );
      scope!.dataVersion.value++;
    });
    await settle(tester);

    expect(find.text('待办'), findsOneWidget);
    expect(find.text('整理错题'), findsOneWidget);
    // 待办行右侧写开始日期（只写自然日）。
    expect(find.text('11月12日'), findsOneWidget);
    // 不再有独立的待复习主区与“全部事项”入口。
    expect(find.text('全部事项'), findsNothing);
    expect(find.text('温故'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页提问输入条固定悬在底栏上方，不随待办出现或滚动改变位置', (tester) async {
    await openApp(tester, clock: () => DateTime(2026, 11, 10, 10));
    final composerFinder = find.descendant(
      of: find.byType(NowPage),
      matching: find.byType(ComposerFrame),
    );
    final panel = tester.widget<AnimatedContainer>(
      find
          .descendant(
            of: composerFinder,
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    expect((panel.decoration! as ShapeDecoration).shadows, isNull);

    final initialComposer = tester.getRect(composerFinder);
    final bottomBar = tester.getRect(find.byType(ZhixinBottomBar));
    expect(initialComposer.bottom, lessThanOrEqualTo(bottomBar.top));

    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '完成今日复习',
        startAt: DateTime(2026, 11, 12),
      );
      for (var i = 0; i < 4; i++) {
        await scope!.testing.conversations.create(title: '历史讨论 $i');
      }
      scope!.dataVersion.value++;
    });
    await settle(tester);

    expect(find.text('待办'), findsOneWidget);
    expect(find.text('完成今日复习'), findsOneWidget);
    final populatedComposer = tester.getRect(composerFinder);
    expect(populatedComposer.top, closeTo(initialComposer.top, 0.5));
    expect(populatedComposer.bottom, closeTo(initialComposer.bottom, 0.5));

    await tester.drag(
      find.byKey(const PageStorageKey('now-scroll')),
      const Offset(0, -180),
    );
    await settle(tester);
    final scrolledComposer = tester.getRect(composerFinder);
    expect(scrolledComposer.top, closeTo(initialComposer.top, 0.5));
    expect(scrolledComposer.bottom, closeTo(initialComposer.bottom, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘起落时输入条平滑衔接停靠位与键盘上沿，不骤停也不沉底', (tester) async {
    const screenHeight = 924.0;
    await openApp(tester, size: const Size(424, screenHeight));
    addTearDown(tester.view.resetViewInsets);
    final composer = find.byType(ComposerFrame);
    final resting = tester.getRect(composer);
    final restingDistance = screenHeight - resting.bottom;

    double expectedBottom(double keyboard) =>
        screenHeight -
        smoothComposerBottom(
          keyboardHeight: keyboard,
          restingBottom: restingDistance,
          gap: 8,
        );

    // 键盘抬起：先停在原位，在交界过渡带内平滑加速贴近键盘上沿，不低于原位。
    double? previousBottom;
    double? previousStep;
    var maxStepJump = 0.0;
    for (final keyboard in const [
      0.0,
      20.0,
      40.0,
      60.0,
      80.0,
      100.0,
      120.0,
      140.0,
      160.0,
      200.0,
      364.0,
    ]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pump();
      final bottom = tester.getRect(composer).bottom;
      expect(
        bottom,
        closeTo(expectedBottom(keyboard), 0.5),
        reason: '键盘抬到 $keyboard 时输入条底边应符合平滑衔接曲线',
      );
      expect(bottom, lessThanOrEqualTo(resting.bottom + 0.01));
      expect(bottom, lessThanOrEqualTo(screenHeight - keyboard - 8 + 0.01));
      if (keyboard >= 160.0) {
        expect(
          bottom,
          closeTo(screenHeight - keyboard - 8, 0.5),
          reason: '键盘完全越过过渡带后应精确贴合键盘上沿 8 点间距',
        );
      }
      if (previousBottom != null && keyboard <= 160.0) {
        final step = previousBottom - bottom;
        if (previousStep != null) {
          maxStepJump = (step - previousStep).abs() > maxStepJump
              ? (step - previousStep).abs()
              : maxStepJump;
        }
        previousStep = step;
      }
      previousBottom = bottom;
    }
    // 等步长推进（每 20 点）时相邻两段位移差平稳，没有折角处的速度跳变。
    expect(maxStepJump, lessThan(8.0));

    // 键盘落下：每一帧都沿用抬升时的曲线，键盘收起时就回到停靠位。
    var last = tester.getRect(composer).bottom;
    for (final keyboard in const [
      300.0,
      240.0,
      160.0,
      120.0,
      100.0,
      80.0,
      60.0,
      40.0,
      20.0,
      0.0,
    ]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pump(const Duration(milliseconds: 16));
      final bottom = tester.getRect(composer).bottom;
      expect(bottom, greaterThanOrEqualTo(last - 0.01), reason: '回落途中不往回弹');
      expect(bottom, closeTo(expectedBottom(keyboard), 0.01));
      last = bottom;
    }
    expect(last, closeTo(resting.bottom, 0.01));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.getRect(composer), resting);

    // 回落途中键盘重新升起：位置连续，最后仍贴在键盘上沿。
    tester.view.viewInsets = const FakeViewPadding(bottom: 364);
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 48));
    tester.view.viewInsets = const FakeViewPadding(bottom: 364);
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      tester.getRect(composer).bottom,
      closeTo(screenHeight - 364 - 8, 0.5),
    );
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(tester.getRect(composer), resting);
    // 输入条回到停靠位后，点按仍能正常聚焦输入。
    await tester.tap(find.byKey(const ValueKey('now-composer-input')));
    await tester.pump();
    final inputFocus = tester
        .widget<forui.FTextField>(
          find.byKey(const ValueKey('now-composer-input')),
        )
        .focusNode;
    expect(inputFocus?.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('收起键盘后再次点提问会唤起输入法，保留草稿和选区', (tester) async {
    await openApp(tester, size: const Size(360, 800));
    final ask = find.byKey(const ValueKey('now-start-ask'));
    await tester.tap(ask);
    await settle(tester);
    final editor = tester.state<EditableTextState>(editableFields().first);
    final input = editor.widget.controller;
    input.value = const TextEditingValue(
      text: '先求导再比较',
      selection: TextSelection.collapsed(offset: 3),
    );
    await tester.pump();
    tester.testTextInput.hide();
    await tester.pump();
    expect(editor.widget.focusNode.hasPrimaryFocus, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(ask);
    await settle(tester);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(input.text, '先求导再比较');
    expect(input.selection.baseOffset, 3);
  });

  testWidgets('小屏大字下三项起步动作直接可见，弹出键盘后仍可用', (tester) async {
    const safe = FakeViewPadding(top: 48, bottom: 24);
    tester.view.viewPadding = safe;
    tester.view.padding = safe;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: const Size(320, 568));

    final scroll = find.byKey(const PageStorageKey('now-scroll'));
    final ask = find.byKey(const ValueKey('now-start-ask'));
    final field = editableFields().first;
    final input = tester.state<EditableTextState>(field);
    void expectVisibleActions() {
      final viewport = tester.getRect(scroll);
      for (final action in ['photo', 'import', 'ask']) {
        final tile = find.byKey(ValueKey('now-start-$action'));
        expect(tile.hitTestable(), findsOneWidget);
        final bounds = tester.getRect(tile);
        expect(bounds.height, greaterThanOrEqualTo(44));
        expect(bounds.top, greaterThanOrEqualTo(viewport.top));
        expect(bounds.bottom, lessThanOrEqualTo(viewport.bottom));
      }
      expect(tester.takeException(), isNull);
    }

    expectVisibleActions();
    expect(find.text('直接问一个问题'), findsOneWidget);
    expect(find.byKey(const ValueKey('now-greeting')), findsOneWidget);
    await tester.tap(ask);
    tester.view.viewInsets = const FakeViewPadding(bottom: 283);
    await settle(tester);
    expectVisibleActions();
    expect(tester.state<EditableTextState>(field), same(input));
    expect(input.widget.focusNode.hasFocus, isTrue);
    expect(
      tester.getRect(scroll).bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(ComposerFrame)).top),
    );
    expect(find.text('提问'), findsOneWidget);
    for (final label in ['拍一道题', '导入材料', '直接问一个问题']) {
      expect(find.bySemanticsLabel(label), findsOneWidget);
    }
    await tester.enterText(field, '方程的两个根都成立吗？');
    tester.view.resetViewInsets();
    await settle(tester);
    expectVisibleActions();
    expect(find.text('直接问一个问题'), findsOneWidget);
    expect(input.widget.controller.text, '方程的两个根都成立吗？');
  });

  testWidgets('小屏大字已有待办时三项引导并排，收起键盘能看清首条时间，展开时提示避开输入条', (tester) async {
    const safe = FakeViewPadding(top: 48, bottom: 24);
    tester.view.viewPadding = safe;
    tester.view.padding = safe;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(
      tester,
      size: const Size(320, 568),
      clock: () => DateTime(2026, 11, 10),
    );
    await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: 'PlanB',
        startAt: DateTime(2026, 11, 11, 9, 30),
      ),
    );
    await waitFor(tester, find.text('PlanB'));
    await settle(tester);

    final scroll = find.byKey(const PageStorageKey('now-scroll'));
    final ask = find.byKey(const ValueKey('now-guide-ask'));
    void expectGuide() {
      final viewport = tester.getRect(scroll);
      for (final action in ['ask', 'photo', 'import']) {
        final entry = find.byKey(ValueKey('now-guide-$action'));
        expect(entry.hitTestable(), findsOneWidget);
        final rect = tester.getRect(entry);
        expect(rect.height, greaterThanOrEqualTo(44));
        expect(rect.top, tester.getRect(ask).top);
        expect(rect.top, greaterThanOrEqualTo(viewport.top));
        expect(rect.bottom, lessThanOrEqualTo(viewport.bottom));
      }
      expect(find.bySemanticsLabel('拍一道题'), findsOneWidget);
      expect(find.bySemanticsLabel('导入材料'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    expectGuide();
    expect(find.byKey(const ValueKey('now-greeting')), findsOneWidget);
    expect(find.text('PlanB').hitTestable(), findsOneWidget);
    expect(
      tester.getRect(find.text('明天 09:30')).bottom,
      lessThanOrEqualTo(tester.getRect(scroll).bottom),
    );

    await tester.tap(ask);
    await tester.enterText(editableFields().first, 'Draft');
    tester.view.padding = const FakeViewPadding(top: 48);
    tester.view.viewInsets = const FakeViewPadding(bottom: 283);
    await settle(tester);
    expectGuide();
    expect(find.byKey(const ValueKey('now-greeting')), findsNothing);
    final context = tester.element(find.byType(NowPage));
    showToast(context, '已添加待办');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final toast = tester.getRect(find.byType(forui.FToast));
    final composer = tester.getRect(find.byType(ComposerFrame));
    expect(toast.bottom, lessThanOrEqualTo(composer.top + 0.5));
    expect(composer.bottom, lessThanOrEqualTo(568 - 283));
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.5, 2.0]) {
    testWidgets('568×320 横屏放大 $scale 倍可看全三项入口、继续提问并滚到完整待办', (tester) async {
      const safe = FakeViewPadding(left: 48, bottom: 24);
      tester.view.viewPadding = safe;
      tester.view.padding = safe;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openApp(
        tester,
        size: const Size(568, 320),
        clock: () => DateTime(2026, 11, 10),
      );

      final scroll = find.byKey(const PageStorageKey('now-scroll'));
      final note = find.byKey(const ValueKey('now-signed-out-note'));
      final frame = find.byType(ComposerFrame);
      final input = editableFields().first;
      void checkVisible(Finder entry) {
        final viewport = tester.getRect(scroll);
        final bounds = tester.getRect(entry);
        expect(bounds.top, greaterThanOrEqualTo(viewport.top));
        expect(bounds.bottom, lessThanOrEqualTo(viewport.bottom));
        expect(bounds.height, greaterThanOrEqualTo(44));
        expect(entry.hitTestable(), findsOneWidget);
      }

      void checkActions(String group) {
        for (final action in ['ask', 'photo', 'import']) {
          checkVisible(find.byKey(ValueKey('now-$group-$action')));
        }
        expect(tester.getRect(note).left, greaterThanOrEqualTo(48));
        expect(
          tester.getRect(note).right,
          lessThan(tester.getRect(frame).left),
        );
        expect(
          tester.getRect(scroll).bottom,
          lessThanOrEqualTo(tester.getRect(frame).top),
        );
        expect(find.bySemanticsLabel('登录与知新对话').hitTestable(), findsOneWidget);
        expect(find.byType(ZhixinBottomBar), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      checkActions('start');
      expect(find.bySemanticsLabel('直接问一个问题'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('now-start-ask')));
      await tester.enterText(input, 'Draft');
      final editor = tester.state<EditableTextState>(input);
      tester.view.padding = const FakeViewPadding(left: 48);
      tester.view.viewInsets = const FakeViewPadding(bottom: 152);
      await settle(tester);
      expect(note, findsNothing);
      expect(tester.state<EditableTextState>(input), same(editor));
      expect(editor.widget.focusNode.hasFocus, isTrue);
      expect(tester.getRect(frame).bottom, lessThanOrEqualTo(320 - 152));
      expect(
        find.byKey(const ValueKey('now-composer-send')).hitTestable(),
        findsOneWidget,
      );
      tester.view.resetViewInsets();
      tester.view.padding = safe;
      await settle(tester);
      checkActions('start');
      expect(tester.state<EditableTextState>(input), same(editor));
      expect(editor.widget.focusNode.hasFocus, isTrue);
      expect(editor.widget.controller.text, 'Draft');

      await tester.runAsync(
        () => scope!.testing.tasks.createItem(
          title: 'PlanH',
          startAt: DateTime(2026, 11, 11, 9, 30),
        ),
      );
      await waitFor(tester, find.text('PlanH'));
      await settle(tester);
      checkActions('guide');
      await tester.drag(scroll, const Offset(0, -220));
      await settle(tester);
      checkVisible(find.byType(NowTodoRow));
      expect(find.text('明天 09:30').hitTestable(), findsOneWidget);
      expect(editor.widget.controller.text, 'Draft');
      expect(tester.takeException(), isNull);
    });
  }

  for (final (size, scale) in const [
    (Size(320, 640), 1.6),
    (Size(360, 640), 1.6),
    (Size(360, 640), 2.0),
    (Size(390, 844), 2.0),
  ]) {
    testWidgets('首页 $size 放大 $scale 倍时内容止于未登录提示上方，末项仍可滚到并点击', (tester) async {
      await openApp(tester, size: size);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();

      final scroll = find.byKey(const PageStorageKey('now-scroll'));
      final note = find.byKey(const ValueKey('now-signed-out-note'));
      final ask = find.byKey(const ValueKey('now-start-ask'));
      expect(
        tester.getRect(scroll).bottom,
        lessThanOrEqualTo(tester.getRect(note).top),
      );
      await tester.ensureVisible(ask);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(ask).bottom,
        lessThanOrEqualTo(tester.getRect(note).top),
      );
      await tester.tap(ask);
      await tester.pump();
      final field = tester.widget<EditableText>(editableFields());
      expect(field.focusNode.hasFocus, isTrue);
      expect(field.maxLines, greaterThan(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('首页取消登录后仍能继续编辑本机问题', (tester) async {
    await openApp(tester, size: const Size(390, 844));
    const text = '为什么函数在这里不可导？';
    await tester.enterText(editableFields().first, text);
    await settle(tester);
    final login = find.bySemanticsLabel('登录与知新对话');
    await tester.tap(login);
    await waitFor(tester, find.text('还没有账号？注册'));
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await waitFor(tester, login);
    await settle(tester);
    expect(
      tester.widget<EditableText>(editableFields().first).controller.text,
      text,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('未登录提示显隐不卸载首页输入条，焦点与输入状态保持原实例', (tester) async {
    await openApp(tester, size: const Size(424, 924));
    addTearDown(tester.view.resetViewInsets);
    await settle(tester);

    expect(find.byKey(const ValueKey('now-signed-out-note')), findsOneWidget);
    final editableFinder = find.descendant(
      of: find.byKey(const ValueKey('now-composer-input')),
      matching: find.byType(EditableText),
    );
    await tester.tap(editableFinder);
    await tester.pump();
    final beforeState = tester.state<EditableTextState>(editableFinder);
    expect(beforeState.widget.focusNode.hasFocus, isTrue);
    expect(beforeState.widget.maxLines, 5);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    expect(find.byKey(const ValueKey('now-signed-out-note')), findsNothing);
    expect(
      identical(tester.state<EditableTextState>(editableFinder), beforeState),
      isTrue,
    );
    expect(beforeState.widget.focusNode.hasFocus, isTrue);

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('now-signed-out-note')), findsOneWidget);
    expect(
      identical(tester.state<EditableTextState>(editableFinder), beforeState),
      isTrue,
    );
    expect(beforeState.widget.focusNode.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  test('smoothComposerBottom 在减少动态效果或无过渡空间时退回分段取大值', () {
    expect(
      smoothComposerBottom(
        keyboardHeight: 77,
        restingBottom: 85,
        gap: 8,
        reduceMotion: true,
      ),
      85,
    );
    expect(
      smoothComposerBottom(keyboardHeight: 77, restingBottom: 8, gap: 8),
      85,
    );
    // 过渡带中点高于停靠位与键盘上沿，但额外留白不超过四分之三个过渡半宽。
    final midpoint = smoothComposerBottom(
      keyboardHeight: 77,
      restingBottom: 85,
      gap: 8,
    );
    expect(midpoint, greaterThan(85));
    expect(midpoint - 85, closeTo(12, 0.01));
  });

  testWidgets('首页短提示避让底部输入条，切到其余栏目时回到仅避让底栏', (tester) async {
    await openApp(tester);
    final nowContext = tester.element(find.byType(NowPage));
    showToast(nowContext, '首页底部提示');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final composer = tester.getRect(
      find.descendant(
        of: find.byType(NowPage),
        matching: find.byType(ComposerFrame),
      ),
    );
    final homeToast = tester.getRect(find.byType(forui.FToast));
    expect(homeToast.bottom, lessThanOrEqualTo(composer.top + 0.5));

    await tester.pump(const Duration(seconds: 5));
    await settle(tester);

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    final recordsContext = tester.element(find.byType(RecordsPage));
    showToast(recordsContext, '记录页底部提示');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final bar = tester.getRect(find.byType(ZhixinBottomBar));
    final recordsToast = tester.getRect(find.byType(forui.FToast));
    expect(recordsToast.bottom, lessThanOrEqualTo(bar.top + 0.5));
    // 记录页没有首页底部输入条，提示不必抬到输入条上方那么高。
    expect(recordsToast.bottom, greaterThan(composer.top));
    expect(tester.takeException(), isNull);
  });
}

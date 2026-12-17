import 'dart:ui' as ui;

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/materials_list.dart';
import 'package:zhixin/ui/features/mine_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/plan_goals_tab.dart';
import 'package:zhixin/ui/features/plan_items_tab.dart';
import 'package:zhixin/ui/features/settings_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/design/zhixin_segmented.dart';

import 'workspace_support.dart';

/// 设置页里某个主题色色块是否被选中；语义里的选中状态是三态。
bool _swatchSelected(WidgetTester tester, String label) =>
    tester
        .getSemantics(find.bySemanticsLabel(label))
        .flagsCollection
        .isSelected ==
    ui.Tristate.isTrue;

void main() {
  registerWorkspaceTests();

  testWidgets('首页读完之后其余三栏已在后台预读，第一次切过去没有骨架', (tester) async {
    await openApp(tester);
    await tester.runAsync(
      () => scope!.chat.discussion.createConversation(title: '预读之后直接看到的主题'),
    );
    await settle(tester);

    // 切栏的第一帧就是内容：记录、安排与“我的”都不再在滑入时摆一段骨架。
    await tester.tap(find.text(tabLearning).last);
    await tester.pump();
    expect(find.byType(ListSkeleton), findsNothing);
    expect(find.widgetWithText(GroupRow, '预读之后直接看到的主题'), findsOneWidget);
    await settle(tester);

    for (final tab in ['安排', '我的']) {
      await tester.tap(find.text(tab).last);
      await tester.pump();
      expect(find.byType(ListSkeleton), findsNothing, reason: tab);
      await settle(tester);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('预读放行后材料页签一并建好，切过去直接是内容', (tester) async {
    await openApp(tester);

    // 学习记录与材料两个页签在预读放行时一起建起来，材料列表已在后台订阅。
    expect(find.byType(MaterialList, skipOffstage: false), findsOneWidget);

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabMaterials));
    await tester.pump();
    expect(find.byType(ListSkeleton), findsNothing);
    expect(find.byType(MaterialList), findsOneWidget);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预读放行后安排的两个页签都已建好', (tester) async {
    await openApp(tester);

    for (final view in <Type>[PlanItemsTab, PlanGoalsTab]) {
      expect(
        find.byType(view, skipOffstage: false),
        findsOneWidget,
        reason: '$view',
      );
    }

    await tester.tap(find.text('安排').last);
    await tester.pump();
    expect(find.byType(ListSkeleton), findsNothing);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('进入我的之后设置页首屏已经预读，打开不再出现骨架', (tester) async {
    await openApp(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.text(tabMine),
      ),
    );
    // 切到“我的”之后等待设置预热完成，直接打开设置。
    await settle(tester);
    await preview(tester, 'mine');

    final entry = find.descendant(
      of: find.byType(MinePage),
      matching: find.widgetWithText(GroupRow, '设置'),
    );
    await tester.scrollUntilVisible(
      entry,
      200,
      scrollable: find
          .descendant(
            of: find.byType(MinePage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await settle(tester);

    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(ListSkeleton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('进入我的之后可以顺利打开账号页', (tester) async {
    await openApp(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.text(tabMine),
      ),
    );
    await settle(tester);

    final signIn = find.text('登录');
    expect(signIn, findsOneWidget);
    await tester.tap(signIn);
    await settle(tester);

    expect(find.byType(AccountPage), findsOneWidget);
    expect(find.byType(ListSkeleton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切栏再回来保留筛选与已读记录，不再回到骨架', (tester) async {
    await openApp(tester);
    await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '切栏之后还要看到的题目'),
    );
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    // 独立题目在“题目与掌握度”页签里；先切过去再筛掌握度。
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    final record = find.widgetWithText(GroupRow, '切栏之后还要看到的题目');
    expect(record, findsOneWidget);

    // 在记录里选一个筛选，再去别的栏目转一圈。
    await tester.tap(find.byKey(const ValueKey('records-filter-entry')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-mastery-unmastered')),
    );
    await settle(tester);
    expect(record, findsOneWidget);

    await tester.tap(find.text('现在').last);
    await settle(tester);
    await tester.tap(find.text(tabLearning).last);
    await tester.pump();

    // 切回来第一帧还是原来的记录与筛选：没有重新回到骨架，也没有丢检索条件。
    expect(find.byType(ListSkeleton), findsNothing);
    expect(record, findsOneWidget);
    expect(
      tester
          .widget<ZhixinHeaderAction>(
            find.byKey(const ValueKey('records-filter-entry')),
          )
          .active,
      isTrue,
    );
    await settle(tester);
    expect(record, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统为深色时生产装配的应用跟随深色主题', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await openApp(tester);

    final app = tester.widget<MaterialApp>(find.byType(MaterialApp).first);
    expect(app.theme, same(zhixinTheme));
    expect(app.darkTheme, same(zhixinDarkTheme));
    expect(app.themeMode, ThemeMode.system);

    final context = tester.element(find.byType(ZhixinBottomBar).first);
    expect(Theme.of(context).brightness, Brightness.dark);
    expect(
      Theme.of(context).scaffoldBackgroundColor,
      zhixinDarkTheme.scaffoldBackgroundColor,
    );
    expect(tester.takeException(), isNull);
    await preview(tester, 'now-dark');
  });

  testWidgets('设置页可以把外观固定为深色或浅色', (tester) async {
    await openApp(tester);
    await openMineEntry(tester, '设置');
    final appearance = find.byType(ZhixinSegmented<ThemeMode>);
    await scrollSettingsTo(tester, appearance);
    expect(appearance, findsOneWidget);

    await tester.tap(
      find.descendant(of: appearance, matching: find.text('深色')),
    );
    await settle(tester);
    expect(
      Theme.of(tester.element(find.byType(SettingsPage))).brightness,
      Brightness.dark,
    );
    await preview(tester, 'settings-dark');

    await scrollSettingsTo(tester, appearance);
    await tester.tap(
      find.descendant(of: appearance, matching: find.text('浅色')),
    );
    await settle(tester);
    expect(
      Theme.of(tester.element(find.byType(SettingsPage))).brightness,
      Brightness.light,
    );
    await preview(tester, 'settings-light');
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换深浅色先让滑块落位，再把整页换成深色', (tester) async {
    await openApp(tester);
    await openMineEntry(tester, '设置');
    final appearance = find.byType(ZhixinSegmented<ThemeMode>);
    await scrollSettingsTo(tester, appearance);
    Brightness shown() =>
        Theme.of(tester.element(find.byType(SettingsPage))).brightness;

    await tester.tap(
      find.descendant(of: appearance, matching: find.text('深色')),
    );
    await tester.pump();

    // 点选那一帧只换选中态：滑块与标签已经选中深色，页面还是浅色，换主题
    // 等这两下动效走完。
    expect(
      tester.widget<ZhixinSegmented<ThemeMode>>(appearance).selected,
      ThemeMode.dark,
    );
    expect(shown(), Brightness.light);

    // 让写文件走完，再推进到动效还没走完的时刻：外观仍然没换。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(shown(), Brightness.light);

    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(shown(), Brightness.dark);
    expect(tester.takeException(), isNull);
    await settle(tester);
  });

  testWidgets('设置页的主题色一行六个色块，点一下立即换色', (tester) async {
    await openApp(tester);
    await openMineEntry(tester, '设置');
    await scrollSettingsTo(tester, find.bySemanticsLabel('蓝主题色'));

    // 六个色块都在，当前选中蓝色。
    for (final accent in ZhixinAccent.values) {
      expect(find.bySemanticsLabel('${accent.label}主题色'), findsOneWidget);
    }
    expect(_swatchSelected(tester, '蓝主题色'), isTrue);

    await tester.tap(find.bySemanticsLabel('玫红主题色'));
    await settle(tester);

    final context = tester.element(find.byType(SettingsPage));
    expect(context.zhixin.colors.primary, const Color(0xFFBE185D));
    expect(_swatchSelected(tester, '玫红主题色'), isTrue);

    expect(_swatchSelected(tester, '蓝主题色'), isFalse);

    // 页面底色不随主题色改变。
    expect(context.zhixin.colors.surface, const Color(0xFFF0F1F2));
    expect(tester.takeException(), isNull);
  });

  // 外观复核用的一页：首页、对话、对话框与底部面板各出浅色与深色两张，
  // 只在设了 ZHIXIN_UI_PREVIEW_DIR 时写图，平时这里只是走一遍这几页的通用断言。
  for (final (name, brightness) in [
    ('light', null),
    ('dark', Brightness.dark),
  ]) {
    testWidgets('外观复核：$name', (tester) async {
      if (brightness != null) {
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      }
      await openApp(tester);
      // 首屏放一件待开始的事项：外观复核也要拍到首页的待办主角行。
      await tester.runAsync(() async {
        final goal = await scope!.testing.tasks.createGoal(
          title: '高等数学 · 导数与微分',
        );
        await scope!.testing.tasks.createItem(
          title: '做完第三章的课后题',
          goalId: goal,
          dueAt: scope!.timePolicy.now,
          estimatedMinutes: 25,
          note: '先看例题，再独立做一遍。',
        );
      });
      await settle(tester);
      await tester.runAsync(() async {
        final id = await scope!.chat.learning.capture(stem: '外观复核的题目');
        final attempt = await scope!.chat.learning.openAttempt(id);
        await scope!.chat.learning.submit(
          attemptId: attempt.id,
          answerText: '先化简再代入',
          isCorrect: true,
        );
      });
      await settle(tester);
      await preview(tester, '$name-home');
      // 待办行铺满气泡卡的内宽，与问候气泡的左缘只差卡片内边距：首页不再有比
      // 其余内容宽出一档的浮岛卡片。
      final pending = tester.getRect(
        find.byKey(const ValueKey('now-activity-island')),
      );
      final greeting = tester.getRect(
        find.byKey(const ValueKey('now-greeting')),
      );
      expect(
        pending.left,
        closeTo(greeting.left + const ZhixinSpace().lg, 0.5),
      );
      expect(
        pending.right,
        closeTo(greeting.right - const ZhixinSpace().lg, 0.5),
      );

      await tester.tap(find.text(tabLearning).last);
      await settle(tester);
      await tester.tap(find.text(recordsTabQuestions));
      await settle(tester);
      await tester.tap(find.widgetWithText(GroupRow, '外观复核的题目'));
      await settle(tester);
      await preview(tester, '$name-learning');

      await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
      await settle(tester);
      final conversation = await tester.runAsync(
        () => scope!.testing.conversations.create(title: '外观复核的对话'),
      );
      await tester.runAsync(() async {
        await scope!.testing.conversations.append(
          conversation!,
          role: MessageRole.user,
          content: '第 8 题又做错了，怎么办',
        );
        await scope!.testing.conversations.append(
          conversation,
          role: MessageRole.assistant,
          content: '先收下这条安排，再自己独立做一遍。',
        );
      });
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => DiscussionPage(conversationId: conversation),
            ),
          );
      await settle(tester);
      await preview(tester, '$name-discussion');

      final dialog = showZhixinAlert<void>(
        context: tester.element(find.byType(DiscussionPage)),
        title: '结束这次讨论',
        content: const Text('记录保留，之后还可以再打开。'),
        cancelLabel: '取消',
        actions: [
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: () {},
            child: const Text('结束讨论'),
          ),
        ],
      );
      await settle(tester);
      expect(find.text('结束这次讨论'), findsOneWidget);
      await preview(tester, '$name-dialog');
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await dialog;
      await settle(tester);

      await tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .maybePop();
      await settle(tester);

      await tester.tap(find.text('现在').last);
      await settle(tester);
      // 首页有继续入口时起步建议排在最后，先滚到这一行再点：只滚到“露出来”
      // 还不够，悬浮输入条会盖住行心。
      final startEntry = find.text('从材料开始学习');
      await tester.scrollUntilVisible(
        startEntry,
        200,
        scrollable: find
            .descendant(
              of: find.byType(NowPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await Scrollable.ensureVisible(
        tester.element(startEntry),
        alignment: 0.25,
      );
      await tester.pumpAndSettle();
      await tester.tap(startEntry.hitTestable());
      await settle(tester);
      // 空库时标题栏与空态各有一个导入入口。
      expect(find.text('导入材料'), findsWidgets);
      await preview(tester, '$name-materials');
      expect(tester.takeException(), isNull);
    });
  }

  // 主题色复核：六个主题色各出浅色与深色两张，拍首页、对话页与设置页的外观
  // 一节；只在设了 ZHIXIN_UI_PREVIEW_DIR 时写图，平时检查换色后页面底色不变、
  // 主色换成选中的主题色。
  for (final accent in ZhixinAccent.values) {
    for (final (name, brightness) in [
      ('light', null),
      ('dark', Brightness.dark),
    ]) {
      testWidgets('主题色复核：${accent.name}-$name', (tester) async {
        if (brightness != null) {
          tester.platformDispatcher.platformBrightnessTestValue = brightness;
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
        }
        await openApp(tester);
        await tester.runAsync(() async {
          final id = await scope!.chat.learning.capture(stem: '主题色的题目');
          final attempt = await scope!.chat.learning.openAttempt(id);
          await scope!.chat.learning.submit(
            attemptId: attempt.id,
            answerText: '先化简再代入',
            isCorrect: true,
          );
        });
        await settle(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(ZhixinBottomBar),
            matching: find.text(tabMine),
          ),
        );
        await settle(tester);
        await openMineEntry(tester, '设置');
        await scrollSettingsTo(
          tester,
          find.bySemanticsLabel('${accent.label}主题色'),
        );
        await tester.tap(find.bySemanticsLabel('${accent.label}主题色'));
        await settle(tester);

        // 换色之后页面底色仍是微灰画布或纯黑，主色换成了选中的主题色。
        final colors = tester.element(find.byType(SettingsPage)).zhixin.colors;
        expect(
          colors.primary,
          accent.primaryFor(brightness ?? Brightness.light),
        );
        expect(
          colors.surface,
          brightness == null
              ? const Color(0xFFF0F1F2)
              : const Color(0xFF000000),
        );
        expect(_swatchSelected(tester, '${accent.label}主题色'), isTrue);
        await preview(tester, 'accent-${accent.name}-$name-settings');

        await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
        await settle(tester);
        await tester.tap(find.text(tabNow).last);
        await settle(tester);
        await preview(tester, 'accent-${accent.name}-$name-home');

        final conversation = await tester.runAsync(
          () => scope!.testing.conversations.create(title: '主题色复核的对话'),
        );
        await tester.runAsync(() async {
          await scope!.testing.conversations.append(
            conversation!,
            role: MessageRole.user,
            content: '第 8 题又做错了，怎么办',
          );
          await scope!.testing.conversations.append(
            conversation,
            role: MessageRole.assistant,
            content: '先收下这条安排，再自己独立做一遍。',
          );
        });
        tester
            .state<NavigatorState>(find.byType(Navigator).first)
            .push(
              MaterialPageRoute<void>(
                builder: (_) => DiscussionPage(conversationId: conversation),
              ),
            );
        await settle(tester);
        await preview(tester, 'accent-${accent.name}-$name-discussion');
        expect(tester.takeException(), isNull);
      });
    }
  }
}

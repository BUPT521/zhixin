import 'dart:ui' as ui;

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/mine_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/features/settings_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/design/zhixin_segmented.dart';

import 'workspace_support.dart';

/// 设置页里某个主题色色块是否被选中；语义里的选中状态是三态。
bool _swatchSelected(WidgetTester tester, String label) =>
    tester
        .getSemantics(find.bySemanticsLabel(label))
        .flagsCollection
        .isSelected ==
    ui.Tristate.isTrue;

/// 底栏里的一栏；正文也可能出现同名文字，所以限定在底栏内找。
Finder _bottomTab(String label) => find.descendant(
  of: find.byType(ZhixinBottomBar),
  matching: find.text(label),
);

/// 学习库顶部的页签分段；切页签只认这一处，不跟正文里的同名文字混淆。
Finder _libraryTab(String label) => find.descendant(
  of: find.byType(ZhixinSegmented<RecordsTab>),
  matching: find.text(label),
);

void main() {
  registerWorkspaceTests();

  testWidgets('首页读完之后其余两栏已在后台预读，第一次切过去没有骨架', (tester) async {
    await openApp(tester);
    final seeded = (await tester.runAsync(() async {
      final questionId = await scope!.chat.learning.capture(
        stem: '预读之后直接看到的题目',
      );
      final conversationId = await scope!.chat.discussion.createConversation(
        title: '预读之后直接看到的主题',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '预读之后直接看到的问题',
      );
      return (questionId: questionId, conversationId: conversationId);
    }))!;
    await settle(tester);

    // 切栏的第一帧就是内容：学习库默认的题目页签与“我的”都不再在滑入时摆一段骨架。
    await tester.tap(_bottomTab(tabLearning));
    await tester.pump();
    expect(find.byType(ListSkeleton), findsNothing);
    expect(
      find.byKey(ValueKey('question-row-${seeded.questionId}')),
      findsOneWidget,
    );
    await settle(tester);

    // 讨论页签也一起预读了，切过去的第一帧直接是记录。
    await tester.tap(_libraryTab(recordsTabDiscussions));
    await tester.pump();
    expect(find.byType(ListSkeleton), findsNothing);
    expect(
      find.byKey(ValueKey('record-row-${seeded.conversationId}')),
      findsOneWidget,
    );
    await settle(tester);

    await tester.tap(_bottomTab(tabMine));
    await tester.pump();
    expect(find.byType(ListSkeleton), findsNothing);
    expect(find.text('未登录'), findsOneWidget);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预读放行后材料页签一并建好，切过去直接是内容', (tester) async {
    await openApp(tester);
    final materialId = (await tester.runAsync(() async {
      final id = await scope!.testing.materials.create(
        title: '预读之后直接看到的讲义',
        totalPages: 5,
      );
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 1,
        content: '第一页原文',
      );
      await scope!.library.material.markRead(id, 1);
      return id;
    }))!;
    await settle(tester);

    // 预读放行时材料页签已经建好：还没切过去，材料列表与进度行都已在后台读到内容。
    expect(
      find.byKey(const ValueKey('records-materials-list'), skipOffstage: false),
      findsOneWidget,
    );
    expect(
      find.byKey(
        ValueKey('material-progress-row-$materialId'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );

    await tester.tap(_bottomTab(tabLearning));
    await settle(tester);
    await tester.tap(_libraryTab(recordsTabMaterials));
    await tester.pump();
    expect(find.byType(ListSkeleton), findsNothing);
    expect(
      find.byKey(const ValueKey('records-materials-list')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('material-progress-row-$materialId')),
      findsOneWidget,
    );
    expect(find.text('预读之后直接看到的讲义'), findsOneWidget);
    expect(find.text('第 1 / 5 页'), findsOneWidget);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预读放行后学习库三个页签都已建好，底栏不再有安排', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final goalId = await scope!.testing.tasks.createGoal(title: '预读放行的目标');
      await scope!.chat.learning.capture(stem: '预读放行的题目', goalId: goalId);
      final materialId = await scope!.testing.materials.create(
        title: '预读放行的材料',
        goalId: goalId,
        totalPages: 2,
      );
      await scope!.testing.materials.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '第一页原文',
      );
      final conversationId = await scope!.chat.discussion.createConversation(
        title: '预读放行的讨论',
        goalId: goalId,
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '预读放行的问题',
      );
    });
    await settle(tester);

    // 底栏只有今天、学习库与我的；安排不再单独占一栏，目标与题目都收在学习库里。
    final bar = tester.widget<ZhixinBottomBar>(find.byType(ZhixinBottomBar));
    expect(bar.items.map((item) => item.label).toList(), [
      tabNow,
      tabLearning,
      tabMine,
    ]);
    expect(_bottomTab('安排'), findsNothing);

    // 预读放行后题目、材料与讨论三个页签一起建好，三份列表在后台都已读到内容。
    for (final key in const [
      'records-questions-list',
      'records-materials-list',
      'records-discussions-list',
    ]) {
      expect(
        find.byKey(ValueKey(key), skipOffstage: false),
        findsOneWidget,
        reason: key,
      );
    }

    await tester.tap(_bottomTab(tabLearning));
    await tester.pump();
    expect(find.byType(ListSkeleton), findsNothing);
    expect(
      find.byKey(const ValueKey('records-questions-list')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('records-goal-chip-all')), findsOneWidget);
    await settle(tester);

    for (final (label, key) in [
      (recordsTabMaterials, 'records-materials-list'),
      (recordsTabDiscussions, 'records-discussions-list'),
      (recordsTabQuestions, 'records-questions-list'),
    ]) {
      await tester.tap(_libraryTab(label));
      await tester.pump();
      expect(find.byType(ListSkeleton), findsNothing, reason: label);
      expect(find.byKey(ValueKey(key)), findsOneWidget, reason: label);
      // 三个页签共用同一条目标筛选条，切页签不把它换掉。
      expect(
        find.byKey(const ValueKey('records-goal-chip-all')),
        findsOneWidget,
        reason: label,
      );
      await settle(tester);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('进入我的之后设置页首屏已经预读，打开不再出现骨架', (tester) async {
    await openApp(tester);
    await tester.tap(_bottomTab(tabMine));
    // 切到“我的”之后等设置入口就绪，直接打开设置。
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
    await tester.tap(_bottomTab(tabMine));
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
    final seeded = (await tester.runAsync(() async {
      final kept = await scope!.chat.learning.capture(stem: '切栏之后还要看到的题目');
      final filtered = await scope!.testing.questions.create(
        stem: '切栏之后应该被筛掉的题目',
        mastery: QuestionMastery.mastered,
        nextReviewAt: null,
      );
      return (kept: kept, filtered: filtered);
    }))!;
    await settle(tester);

    await tester.tap(_bottomTab(tabLearning));
    await settle(tester);
    final keptRow = find.byKey(ValueKey('question-row-${seeded.kept}'));
    final filteredRow = find.byKey(ValueKey('question-row-${seeded.filtered}'));
    expect(keptRow, findsOneWidget);
    expect(filteredRow, findsOneWidget);

    // 题目页签的行内“掌握度”筛选：选中“未掌握”之后面板收起并立即生效。
    await tester.tap(find.byKey(const ValueKey('records-filter-mastery')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-mastery-unmastered')),
    );
    await settle(tester);
    expect(keptRow, findsOneWidget);
    expect(filteredRow, findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('records-filter-mastery')),
        matching: find.text(QuestionMastery.unmastered.label),
      ),
      findsOneWidget,
    );
    // 生效的筛选给出“清除”出口；旧的顶栏筛选入口不再出现。
    expect(find.byKey(const ValueKey('records-filter-clear')), findsOneWidget);
    expect(find.byKey(const ValueKey('records-filter-entry')), findsNothing);

    await tester.tap(_bottomTab(tabNow));
    await settle(tester);
    await tester.tap(_bottomTab(tabLearning));
    await tester.pump();

    // 切回来第一帧还是原来的记录与筛选：没有重新回到骨架，也没有丢检索条件。
    expect(find.byType(ListSkeleton), findsNothing);
    expect(keptRow, findsOneWidget);
    expect(filteredRow, findsNothing);
    expect(find.byKey(const ValueKey('records-filter-clear')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('records-filter-mastery')),
        matching: find.text(QuestionMastery.unmastered.label),
      ),
      findsOneWidget,
    );
    await settle(tester);
    expect(keptRow, findsOneWidget);
    expect(filteredRow, findsNothing);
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
    expect(Theme.of(context).scaffoldBackgroundColor, const Color(0xFF000000));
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

    // 页面底色不随主题色改变：浅色页面是中性浅灰，卡片才是纯白。
    expect(context.zhixin.colors.surface, const Color(0xFFF0F1F2));
    expect(Theme.of(context).scaffoldBackgroundColor, const Color(0xFFF0F1F2));
    expect(context.zhixin.colors.card, const Color(0xFFFFFFFF));
    expect(tester.takeException(), isNull);
  });

  // 外观复核用的一页：首页、学习库、题目页、材料页、讨论页与对话框各出浅色与
  // 深色两张，只在设了 ZHIXIN_UI_PREVIEW_DIR 时写图，平时这里只是走一遍这几页的
  // 通用断言。
  for (final (name, brightness) in [
    ('light', null),
    ('dark', Brightness.dark),
  ]) {
    testWidgets('外观复核：$name', (tester) async {
      if (brightness != null) {
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      }
      final now = DateTime(2026, 12, 17, 10);
      await openApp(tester, clock: () => now);
      final seeded = (await tester.runAsync(() async {
        // 首屏放一件待开始的事项：外观复核也要拍到首页的待办主角行。
        final goal = await scope!.testing.tasks.createGoal(
          title: '高等数学 · 导数与微分',
        );
        await scope!.testing.tasks.createItem(
          title: '做完第三章的课后题',
          goalId: goal,
          dueAt: now,
          estimatedMinutes: 25,
          note: '先看例题，再独立做一遍。',
        );
        final questionId = await scope!.chat.learning.capture(stem: '外观复核的题目');
        final attempt = await scope!.chat.learning.openAttempt(questionId);
        await scope!.chat.learning.submit(
          attemptId: attempt.id,
          answerText: '先化简再代入',
          isCorrect: true,
        );
        final materialId = await scope!.testing.materials.create(
          title: '外观复核的讲义',
          totalPages: 2,
        );
        await scope!.testing.materials.addPage(
          materialId: materialId,
          pageNo: 1,
          content: '第一页：导数与微分的定义。',
        );
        await scope!.testing.materials.addPage(
          materialId: materialId,
          pageNo: 2,
          content: '第二页：求导法则。',
        );
        await scope!.library.material.markRead(materialId, 1);
        final conversationId = await scope!.testing.conversations.create(
          title: '外观复核的对话',
        );
        await scope!.testing.conversations.append(
          conversationId,
          role: MessageRole.user,
          content: '第 8 题又做错了，怎么办',
        );
        await scope!.testing.conversations.append(
          conversationId,
          role: MessageRole.assistant,
          content: '先收下这条安排，再自己独立做一遍。',
        );
        return (
          questionId: questionId,
          materialId: materialId,
          conversationId: conversationId,
        );
      }))!;
      await settle(tester);
      expect(find.byType(NowPage), findsOneWidget);
      await preview(tester, '$name-home');

      // 有内容的今天页：温故区、今天时间条与快到期的事项都从问候的页边开始，
      // 主操作行铺到同一条右页边；旧版比正文宽出一档的活动浮岛已移除。
      expect(find.byKey(const ValueKey('now-activity-island')), findsNothing);
      final greeting = tester.getRect(
        find.byKey(const ValueKey('now-greeting')),
      );
      for (final title in const ['温故', '今日投入', '快到期的事项']) {
        expect(
          tester.getRect(find.text(title)).left,
          closeTo(greeting.left, 0.5),
          reason: '$title 与问候左对齐',
        );
      }
      expect(
        tester.getRect(find.byKey(const ValueKey('now-review-count'))).left,
        closeTo(greeting.left, 0.5),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('now-review-progress'))).right,
        closeTo(greeting.right, 0.5),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('now-review-primary'))).left,
        closeTo(greeting.left, 0.5),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('now-focus-entry'))).right,
        closeTo(greeting.right, 0.5),
      );

      // 学习库默认题目页签，点题目行进入题目页。
      await tester.tap(_bottomTab(tabLearning));
      await settle(tester);
      await preview(tester, '$name-library');
      final questionRow = find.byKey(
        ValueKey('question-row-${seeded.questionId}'),
      );
      expect(questionRow, findsOneWidget);
      await tester.tap(questionRow);
      await settle(tester);
      expect(find.byType(LearningPage), findsOneWidget);
      await preview(tester, '$name-learning');
      await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
      await settle(tester);

      // 材料页签预读后直接有材料行，点进度行进入材料页。
      await tester.tap(_libraryTab(recordsTabMaterials));
      await settle(tester);
      final materialRow = find.byKey(
        ValueKey('material-progress-row-${seeded.materialId}'),
      );
      expect(materialRow, findsOneWidget);
      await tester.tap(materialRow);
      await settle(tester);
      expect(find.byType(MaterialDetailPage), findsOneWidget);
      await preview(tester, '$name-materials');
      await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
      await settle(tester);

      // 讨论页签里的记录点开是讨论页，对话框与旧版保持同一外观。
      await tester.tap(_libraryTab(recordsTabDiscussions));
      await settle(tester);
      final conversationRow = find.byKey(
        ValueKey('record-row-${seeded.conversationId}'),
      );
      expect(conversationRow, findsOneWidget);
      await tester.tap(conversationRow);
      await settle(tester);
      expect(find.byType(DiscussionPage), findsOneWidget);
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

      await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
      await settle(tester);
      expect(find.byType(RecordsPage), findsOneWidget);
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
        await tester.tap(_bottomTab(tabMine));
        await settle(tester);
        await openMineEntry(tester, '设置');
        await scrollSettingsTo(
          tester,
          find.bySemanticsLabel('${accent.label}主题色'),
        );
        await tester.tap(find.bySemanticsLabel('${accent.label}主题色'));
        await settle(tester);

        // 换色之后页面底色仍是浅灰或纯黑，主色换成了选中的主题色。
        final context = tester.element(find.byType(SettingsPage));
        final colors = context.zhixin.colors;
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
        expect(Theme.of(context).scaffoldBackgroundColor, colors.surface);
        expect(_swatchSelected(tester, '${accent.label}主题色'), isTrue);
        await preview(tester, 'accent-${accent.name}-$name-settings');

        await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
        await settle(tester);
        await tester.tap(_bottomTab(tabNow));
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

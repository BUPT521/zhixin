import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/ui/design/companion_badge.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/design/dot_paper_background.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/now_widgets.dart';
import 'package:zhixin/ui/features/search_page.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 首页顶栏与背景：两枚入口、人格介绍，以及高对比度下的点阵背景。
void main() {
  registerWorkspaceTests();

  testWidgets('全局搜索按范围分组，切换范围保留关键词，清空后不恢复旧查询', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      for (var i = 0; i < 4; i++) {
        await scope!.testing.tasks.createItem(title: '矩阵练习$i');
      }
    });
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    Finder field(String range) => find.descendant(
      of: find.byKey(ValueKey('$range-search-field')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field('all'), '矩阵');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
    expect(find.textContaining('矩阵练习'), findsNWidgets(3));
    await tester.tap(find.text('查看全部'));
    await settle(tester);
    expect(tester.widget<EditableText>(field('plan')).controller.text, '矩阵');
    expect(find.textContaining('矩阵练习'), findsNWidgets(4));
    await tester.tap(find.text('记忆').first);
    await settle(tester);
    expect(tester.widget<EditableText>(field('memory')).controller.text, '矩阵');
    await tester.tap(find.text('记录').first);
    await settle(tester);
    expect(tester.widget<EditableText>(field('records')).controller.text, '矩阵');
    await tester.enterText(field('records'), '');
    await tester.tap(find.text('全部').first);
    await settle(tester);
    expect(tester.widget<EditableText>(field('all')).controller.text, isEmpty);
    expect(find.textContaining('矩阵练习'), findsNothing);
  });

  testWidgets('顶栏两枚入口与人格介绍分别打开新讨论、搜索与人格页', (tester) async {
    await openApp(tester);
    await preview(tester, 'now-welcome');
    // 输入框里先写一句：左上“新建”把它带进讨论，没有发送就退回时草稿还在。
    await tester.enterText(editableFields().first, '顶栏草稿');
    tester.testTextInput.hide();
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('now-new-discussion')));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('顶栏草稿'), findsWidgets);
    await preview(tester, 'discussion-welcome');
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);
    expect(find.text('顶栏草稿'), findsOneWidget);

    // 内容区顶部的人格介绍：没有人格时写“知新”，打开风格面板换一个，回来跟着换名。
    expect(find.text('知新'), findsOneWidget);
    await tester.tap(find.text('知新'));
    await settle(tester);
    expect(find.text('对话与学习风格'), findsOneWidget);
    await tester.tap(find.text('简短直接'));
    await settle(tester);
    await tester.tapAt(const Offset(20, 100));
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);
    expect(find.text('简短直接'), findsOneWidget);
    expect(find.text('知新'), findsNothing);

    // 右侧的搜索默认查找全部范围。
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.byKey(const ValueKey('all-search-field')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('风格取消选择之后介绍写回知新', (tester) async {
    await openApp(tester);
    await tester.runAsync(
      () => scope!.settings.personas.setActive('brief-coach'),
    );
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text('现在').last);
    await settle(tester);
    expect(find.text('简短直接'), findsOneWidget);

    await tester.runAsync(() => scope!.settings.personas.setActive(null));
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text('现在').last);
    await settle(tester);
    expect(find.text('知新'), findsOneWidget);
    expect(find.text('简短直接'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶栏两枚入口是圆形液态玻璃，与人格头像落在同一条中线', (tester) async {
    await openApp(tester);
    const size = NowHeader.actionSize;
    for (final key in const ['now-new-discussion', 'now-search']) {
      final glass = find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(ZhixinLiquidGlass),
      );
      expect(glass, findsOneWidget, reason: '$key 是液态玻璃按钮');
      // 圆角按边长取半，44 见方的入口因此是圆，与圆形的人格头像同一种形状。
      expect(
        tester.widget<ZhixinLiquidGlass>(glass).borderRadius,
        const BorderRadius.all(Radius.circular(size / 2)),
      );
      final rect = tester.getRect(find.byKey(ValueKey(key)));
      expect(rect.width, size);
      expect(rect.height, size);
    }
    // 头像 56 见方，与两枚 44 的入口同一条中线，顶缘因此高过它们。
    final avatar = tester.getRect(
      find.byKey(const ValueKey('now-persona-avatar')),
    );
    final left = tester.getRect(
      find.byKey(const ValueKey('now-new-discussion')),
    );
    final right = tester.getRect(find.byKey(const ValueKey('now-search')));
    expect(avatar.width, 56);
    expect(avatar.height, 56);
    expect(avatar.center.dy, closeTo(left.center.dy, 0.5));
    expect(avatar.center.dy, closeTo(right.center.dy, 0.5));
    expect(avatar.top, lessThan(left.top));
    expect(avatar.top, lessThan(right.top));
    expect(left.top, closeTo(right.top, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('未启用人格时头像底色跟随主题，中央显示知新图标', (tester) async {
    await openApp(tester);
    final colors = tester.element(find.byType(NowPage)).zhixin.colors;
    final mark = tester.widget<ZhixinMark>(
      find.descendant(
        of: find.byKey(const ValueKey('now-persona-avatar')),
        matching: find.byType(ZhixinMark),
      ),
    );
    expect(mark.size, 28);
    expect(
      find.ancestor(
        of: find.byWidget(mark),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is ShapeDecoration &&
              (widget.decoration as ShapeDecoration).color ==
                  colors.primaryContainer,
        ),
      ),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('移除动画时首页和新讨论直接显示静止的幼苗', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await openApp(tester);

    // 首页人格头像不再画光环。
    expect(find.byType(CompanionBadge), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('now-persona-avatar')),
        matching: find.byType(ZhixinMark),
      ),
      findsOneWidget,
    );

    void expectStaticBadge() {
      final badge = find.byType(CompanionBadge);
      expect(
        find.descendant(of: badge, matching: find.byType(ZhixinMark)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: badge,
          matching: find.byType(TweenAnimationBuilder<double>),
        ),
        findsNothing,
      );
    }

    await tester.tap(find.byKey(const ValueKey('now-new-discussion')));
    await settle(tester);
    expect(find.text('从一个问题开始'), findsOneWidget);
    await preview(tester, 'discussion-empty');
    expectStaticBadge();
    expect(tester.takeException(), isNull);
  });

  testWidgets('高对比度下不画点阵背景和新讨论头像光环', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(highContrast: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await openApp(tester);

    Finder dots() => find.descendant(
      of: find.byType(DotPaperBackground),
      matching: find.byType(CustomPaint),
    );
    expect(find.byType(DotPaperBackground), findsOneWidget);
    expect(dots(), findsNothing);
    expect(find.byType(CompanionBadge), findsNothing);
    // 玻璃退回实色：顶栏两枚入口在“高对比度”下不采样背景。
    expect(
      find.descendant(
        of: find.byType(NowHeader),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('now-new-discussion')));
    await settle(tester);
    expect(find.text('从一个问题开始'), findsOneWidget);
    final badge = find.byType(CompanionBadge);
    expect(badge, findsOneWidget);
    Finder rings() => find.descendant(
      of: badge,
      matching: find.byType(TweenAnimationBuilder<double>),
    );
    expect(rings(), findsNothing);

    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    await tester.pump();
    expect(dots(), findsOneWidget);
    expect(rings(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页滚动后顶栏显示羽化层，回到顶部时收起', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '完成今日练习',
        estimatedMinutes: 20,
      );
      for (var i = 0; i < 4; i++) {
        await scope!.testing.conversations.create(title: '讨论 $i');
      }
      scope!.dataVersion.value++;
    });
    await settle(tester);

    Finder feather() => find.descendant(
      of: find.byType(NowHeader),
      matching: find.byKey(const ValueKey('zhixin-header-feather')),
    );
    expect(feather(), findsNothing);

    await tester.drag(
      find.byKey(const PageStorageKey('now-scroll')),
      const Offset(0, -160),
    );
    await settle(tester);
    expect(feather(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页首读入场用 FadeTransition 与重绘边界，不用 Opacity', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    for (var i = 0; i < 40 && find.text('也可以从一件小事开始').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 5),
      );
    }

    final card = find.text('也可以从一件小事开始');
    expect(card, findsOneWidget);
    expect(
      find.ancestor(of: card, matching: find.byType(FadeTransition)),
      findsWidgets,
    );
    expect(
      find.ancestor(of: card, matching: find.byType(RepaintBoundary)),
      findsWidgets,
    );
    expect(
      find.ancestor(of: card, matching: find.byType(Opacity)),
      findsNothing,
    );
    await settle(tester);
    expect(tester.takeException(), isNull);
  });
}

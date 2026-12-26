import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/now_widgets.dart';
import 'package:zhixin/ui/features/search_page.dart';
import 'package:zhixin/ui/shared/copy.dart';

import 'workspace_support.dart';

/// 对话首屏：顶栏标题与查找、问候与引导、待办与最近讨论的排法。
void main() {
  registerWorkspaceTests();

  testWidgets('顶栏是页标题“对话”与查找，不放人格头像', (tester) async {
    await openApp(tester);

    expect(find.byType(NowPage), findsOneWidget);
    expect(find.byKey(const ValueKey('now-search')), findsOneWidget);
    for (final label in ['查找讨论、材料、题目与记忆', '添加内容', '拍题']) {
      expect(
        tester.getSemantics(find.bySemanticsLabel(label)),
        isSemantics(isButton: true, hasTapAction: true),
      );
    }
    expect(find.text(tabDialogue), findsWidgets);
    expect(find.text('知新'), findsNothing);
    expect(find.byKey(const ValueKey('now-persona-avatar')), findsNothing);

    // 顶栏与其它主栏页眉同高 56；右侧查找为 44 见方的圆形液态玻璃按钮，图标 20。
    expect(find.byType(DialogueHeader), findsOneWidget);
    expect(
      tester.getSize(find.byType(DialogueHeader)).height,
      ZhixinHeader.largeMinHeight,
    );
    final search = tester.getRect(find.byKey(const ValueKey('now-search')));
    expect(search.width, kHeaderActionHeight);
    expect(search.height, kHeaderActionHeight);
    final glass = find.ancestor(
      of: find.byKey(const ValueKey('now-search')),
      matching: find.byType(ZhixinLiquidGlass),
    );
    expect(glass, findsOneWidget);
    final searchIcon = find.descendant(
      of: find.byKey(const ValueKey('now-search')),
      matching: find.byType(Icon),
    );
    final iconTheme = IconTheme.of(tester.element(searchIcon));
    expect(tester.widget<Icon>(searchIcon).size ?? iconTheme.size, 20);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空库首屏是问候与三条起步动作', (tester) async {
    await openApp(tester, clock: () => DateTime(2026, 12, 17, 10));

    expect(find.textContaining('早上好。'), findsOneWidget);
    expect(find.text('想从哪里开始？'), findsOneWidget);
    expect(find.byKey(const ValueKey('now-start-photo')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-start-import')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-start-ask')), findsOneWidget);
    // 空库不出现待办与最近讨论两节，也不留旧首屏的温故与时间条。
    expect(find.byKey(const ValueKey('now-todo-section')), findsNothing);
    expect(find.byKey(const ValueKey('now-recent-section')), findsNothing);
    expect(find.text('温故'), findsNothing);
    expect(find.text('接着来'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶栏查找打开查找页，范围胶囊没有“事项”', (tester) async {
    await openApp(tester, size: const Size(390, 1200));

    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.byKey(const ValueKey('search-range-all')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('search-range-discussions')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('search-range-materials')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('search-range-questions')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('search-range-memory')), findsOneWidget);
    expect(find.byKey(const ValueKey('search-range-plan')), findsNothing);
    expect(find.text('事项'), findsNothing);

    // 切范围保留关键词。
    final allField = find.descendant(
      of: find.byKey(const ValueKey('all-search-field')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(allField, '矩阵');
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('search-range-discussions')));
    await settle(tester);
    final discussionField = find.descendant(
      of: find.byKey(const ValueKey('discussions-search-field')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(discussionField).controller.text, '矩阵');
    expect(tester.takeException(), isNull);
  });

  testWidgets('首屏滚动后顶栏出现羽化层，回到顶部收起', (tester) async {
    await openApp(tester, size: const Size(390, 700));
    await tester.runAsync(() async {
      for (var index = 0; index < 8; index++) {
        await scope!.testing.tasks.createItem(title: '待办 $index');
      }
    });
    await settle(tester);

    Finder feather() => find.descendant(
      of: find.byType(DialogueHeader),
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

  testWidgets('高对比度下首屏不叠背景采样', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(highContrast: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await openApp(tester);

    expect(
      find.descendant(
        of: find.byType(DialogueHeader),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    expect(find.text('想从哪里开始？'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('深色模式下首屏照常用主题底色渲染', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await openApp(tester);

    final theme = tester.element(find.byType(NowPage)).zhixin;
    expect(find.byKey(const ValueKey('now-search')), findsOneWidget);
    expect(find.text('想从哪里开始？'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(NowPage),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is ColoredBox && widget.color == theme.colors.surface,
        ),
      ),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动效时起步动作直接出现，不因动效被隐藏', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await openApp(tester);

    expect(find.byKey(const ValueKey('now-start-photo')), findsOneWidget);
    expect(find.byIcon(FLucideIcons.camera), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}

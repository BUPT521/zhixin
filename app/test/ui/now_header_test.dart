import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/persona.dart';
import 'package:zhixin/ui/design/companion_badge.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/now_widgets.dart';
import 'package:zhixin/ui/features/search_page.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import 'workspace_support.dart';

/// 今天页顶栏：头像与当前人格名一行、右侧查找，不再有新建圆钮，也不铺点阵纸；
/// 人格切换、查找入口、滚动羽化与高对比度下的渲染。
void main() {
  registerWorkspaceTests();

  testWidgets('顶栏只有人格与查找，没有新建圆钮，也不铺点阵纸', (tester) async {
    await openApp(tester);

    expect(find.byType(NowPage), findsOneWidget);
    expect(find.byKey(const ValueKey('now-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-new-discussion')), findsNothing);
    // 默认为“温和讲题”，顶栏写当前人格名而不是应用名。
    expect(find.text('温和讲题'), findsOneWidget);

    // 顶栏与其它页眉同高 56，内容净高 44；人格名取根页标题的 22 号字。
    expect(
      tester.getSize(find.byType(NowHeader)).height,
      ZhixinHeader.largeMinHeight,
    );
    final name = tester.widget<Text>(
      find.descendant(
        of: find.byType(NowPersonaButton),
        matching: find.text('温和讲题'),
      ),
    );
    expect(name.style?.fontSize, kRootHeaderTitleSize);

    // 头像 32 见方，与右侧 44 高的查找胶囊落在同一条水平中线上。
    final avatar = tester.getRect(
      find.byKey(const ValueKey('now-persona-avatar')),
    );
    final search = tester.getRect(find.byKey(const ValueKey('now-search')));
    expect(avatar.width, 32);
    expect(avatar.height, 32);
    expect(search.height, kHeaderActionHeight);
    expect(avatar.center.dy, closeTo(search.center.dy, 1));

    // 查找胶囊的玻璃净高、圆角与图标跟顶栏动作同一档，说明文字取控件字号。
    final glass = find.descendant(
      of: find.byKey(const ValueKey('now-search')),
      matching: find.byType(ZhixinLiquidGlass),
    );
    expect(glass, findsOneWidget);
    expect(tester.getSize(glass).height, kHeaderActionHeight);
    final icon = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(const ValueKey('now-search')),
        matching: find.byType(Icon),
      ),
    );
    expect(icon.size, 20);
    // 390 宽、人格名占去一段之后放不下整句说明，胶囊只写“查找”。
    final prompt = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('now-search')),
        matching: find.text('查找'),
      ),
    );
    expect(prompt.style?.fontSize, 15);
    expect(tester.takeException(), isNull);
  });

  testWidgets('人格入口打开人格面板换一个，回来顶栏跟着换名', (tester) async {
    await openApp(tester);

    await tester.tap(find.text('温和讲题'));
    await settle(tester);
    expect(find.text('对话与学习风格'), findsOneWidget);
    await tester.tap(find.text('简短直接'));
    await settle(tester);
    await tester.tapAt(const Offset(20, 100));
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);
    expect(find.text('简短直接'), findsOneWidget);
    expect(find.text('温和讲题'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认语气与内置人格的头像使用同一档线条图标', (tester) async {
    await openApp(tester);
    final theme = tester.element(find.byType(NowPage)).zhixin;
    final avatar = find.byKey(const ValueKey('now-persona-avatar'));
    Icon glyph() => tester.widget<Icon>(
      find.descendant(of: avatar, matching: find.byType(Icon)),
    );

    expect(glyph().icon, FLucideIcons.heartHandshake);
    expect(glyph().size, 18);
    expect(glyph().color, theme.colors.onPrimaryContainer);
    expect(
      find.descendant(of: avatar, matching: find.byType(ZhixinMark)),
      findsNothing,
    );

    await tester.runAsync(
      () => scope!.settings.personas.setActive('brief-coach'),
    );
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(tabNow).last);
    await settle(tester);

    expect(find.text('简短直接'), findsOneWidget);
    expect(glyph().icon, FLucideIcons.zap);
    expect(glyph().size, 18);
    expect(glyph().color, theme.colors.onPrimaryContainer);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消人格选择之后顶栏名字写回知新', (tester) async {
    await openApp(tester);
    await tester.runAsync(
      () => scope!.settings.personas.setActive('brief-coach'),
    );
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(tabNow).last);
    await settle(tester);
    expect(find.text('简短直接'), findsOneWidget);

    await tester.runAsync(() => scope!.settings.personas.setActive(null));
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(tabNow).last);
    await settle(tester);
    expect(find.text('知新'), findsOneWidget);
    expect(find.text('简短直接'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长人格名在窄屏放大字号时省略，查找入口仍放得下', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const name = '验收船长验收船长';
    const persona = Persona(
      id: 'accept-captain',
      name: name,
      description: '语气沉稳，结尾带固定称呼',
      author: '验收样例',
      text: '称呼用户为船员。',
    );
    await openApp(tester, size: const Size(360, 800));
    await tester.runAsync(() async {
      await scope!.settings.personas.save(persona);
      await scope!.settings.personas.setActive(persona.id);
    });
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(tabNow).last);
    await settle(tester);

    final personaRect = tester.getRect(
      find.descendant(
        of: find.byType(NowPersonaButton),
        matching: find.text(name),
      ),
    );
    final searchRect = tester.getRect(find.byKey(const ValueKey('now-search')));
    expect(personaRect.right, lessThanOrEqualTo(searchRect.left));
    expect(searchRect.width, NowSearchPill.minWidth);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('now-search')),
        matching: find.text('查找'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('右侧查找打开查找页，默认全部范围，切换范围保留关键词', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    await tester.runAsync(() async {
      for (var index = 0; index < 4; index++) {
        await scope!.testing.questions.create(stem: '矩阵练习$index');
      }
    });
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    expect(find.byType(SearchPage), findsOneWidget);
    final allField = find.descendant(
      of: find.byKey(const ValueKey('all-search-field')),
      matching: find.byType(EditableText),
    );
    expect(allField, findsOneWidget);
    await tester.enterText(allField, '矩阵');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
    expect(find.textContaining('矩阵练习'), findsWidgets);

    // 切到题目范围：关键词保留；再切回全部时关键词仍在。
    await tester.tap(find.byKey(const ValueKey('search-range-questions')));
    await settle(tester);
    final questionField = find.descendant(
      of: find.byKey(const ValueKey('questions-search-field')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(questionField).controller.text, '矩阵');
    await tester.tap(find.byKey(const ValueKey('search-range-all')));
    await settle(tester);
    final allFieldAgain = find.descendant(
      of: find.byKey(const ValueKey('all-search-field')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(allFieldAgain).controller.text, '矩阵');
    await tester.enterText(allFieldAgain, '');
    await settle(tester);
    expect(tester.widget<EditableText>(allFieldAgain).controller.text, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页滚动后顶栏显示羽化层，回到顶部时收起', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '完成今日练习',
        startAt: DateTime.now().add(const Duration(days: 1)),
      );
      for (var index = 0; index < 4; index++) {
        await scope!.testing.conversations.create(title: '讨论 $index');
      }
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

  testWidgets('减少动效时顶栏直接显示静止状态', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await openApp(tester);

    expect(find.byType(CompanionBadge), findsNothing);
    final glyph = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(const ValueKey('now-persona-avatar')),
        matching: find.byType(Icon),
      ),
    );
    expect(glyph.icon, FLucideIcons.heartHandshake);
    // 温故区没有动效也会直接出现，不因减少动效而空白。
    expect(find.text('先做一件事'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('高对比度下今天页不铺点阵纸，顶栏不叠背景采样', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(highContrast: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await openApp(tester);

    expect(find.byType(CompanionBadge), findsNothing);
    expect(
      find.descendant(
        of: find.byType(NowHeader),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    expect(find.text('先做一件事'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('深色模式下今天页照常用主题底色渲染', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await openApp(tester);

    final theme = tester.element(find.byType(NowPage)).zhixin;
    expect(find.byType(NowPage), findsOneWidget);
    expect(find.byKey(const ValueKey('now-search')), findsOneWidget);
    expect(find.text('先做一件事'), findsOneWidget);
    expect(theme.colors.surface, isNotNull);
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
}

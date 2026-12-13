import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/discussion_page.dart';
import 'package:zhixin/ui/dot_paper_background.dart';
import 'package:zhixin/ui/now_page.dart';
import 'package:zhixin/ui/now_widgets.dart';
import 'package:zhixin/ui/persona_page.dart';
import 'package:zhixin/ui/records_search_page.dart';
import 'package:zhixin/ui/zhixin_glass.dart';

import 'workspace_support.dart';

/// 首页顶栏与背景：两枚入口、人格介绍，以及高对比度下的点阵背景。
void main() {
  registerWorkspaceTests();

  testWidgets('顶栏两枚入口与人格介绍分别打开新讨论、搜索与人格页', (tester) async {
    await openApp(tester);
    // 输入框里先写一句：左上“新建”把它带进讨论，没有发送就退回时草稿还在。
    await tester.enterText(editableFields().first, '顶栏草稿');
    tester.testTextInput.hide();
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('now-new-discussion')));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('顶栏草稿'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);
    expect(find.text('顶栏草稿'), findsOneWidget);

    // 内容区顶部的人格介绍：没有人格时写“知新”，进人格页换一个，回来跟着换名。
    expect(find.text('知新'), findsOneWidget);
    await tester.tap(find.text('知新'));
    await settle(tester);
    expect(find.byType(PersonaPage), findsOneWidget);
    await tester.tap(find.text('简短直接'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);
    expect(find.text('简短直接'), findsOneWidget);
    expect(find.text('知新'), findsNothing);

    // 右侧的搜索打开记录查找。
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    expect(find.byType(RecordsSearchPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('人格插件停用之后介绍写回知新', (tester) async {
    await openApp(tester);
    await tester.runAsync(
      () => scope!.services.plugins.runtime.setActivePersona('brief-coach'),
    );
    await tester.tap(find.text('记录').last);
    await settle(tester);
    await tester.tap(find.text('现在').last);
    await settle(tester);
    expect(find.text('简短直接'), findsOneWidget);

    await tester.runAsync(
      () => scope!.services.plugins.runtime.setEnabled('persona', false),
    );
    await tester.tap(find.text('记录').last);
    await settle(tester);
    await tester.tap(find.text('现在').last);
    await settle(tester);
    expect(find.text('知新'), findsOneWidget);
    expect(find.text('简短直接'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶栏两枚入口是液态玻璃，人格头像的顶缘高过它们', (tester) async {
    await openApp(tester);
    for (final key in const ['now-new-discussion', 'now-search']) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(ZhixinLiquidGlass),
        ),
        findsOneWidget,
        reason: '$key 是圆形液态玻璃按钮',
      );
    }
    // 头像压在顶栏这一带：内容从状态栏下方起算，头像比两枚 44 的入口高一截。
    final persona = tester.getRect(find.byType(NowPersonaIntro));
    final left = tester.getRect(
      find.byKey(const ValueKey('now-new-discussion')),
    );
    final right = tester.getRect(find.byKey(const ValueKey('now-search')));
    expect(persona.top, lessThan(left.top));
    expect(persona.top, lessThan(right.top));
    expect(left.top, closeTo(right.top, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('高对比度下不画点阵背景', (tester) async {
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
    // 玻璃退回实色：顶栏两枚入口在“高对比度”下不采样背景。
    expect(
      find.descendant(
        of: find.byType(NowHeader),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );

    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    await tester.pump();
    expect(dots(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

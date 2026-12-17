import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/paged_result.dart';
import 'package:zhixin/application/plan_search.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/features/plan_search_panel.dart';
import 'package:zhixin/ui/features/search_page.dart';
import 'package:zhixin/ui/shared/search_page_frame.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 事项查找：关键词、目标、状态与日期筛选，结果点开回到对应内容，分页能翻到
/// 最早一条，快速改条件只显示最后一次结果；计划筛选只在事项范围生效。
void main() {
  registerWorkspaceTests();

  /// 轮询到目标控件出现；查找读取在后台完成，不能依赖 pumpAndSettle 收尾。
  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 320,
  }) async {
    for (var round = 0; round < rounds; round++) {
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

  /// 推入查找页并等推入过渡落定；事项的入口只指定初始范围与可选的共用筛选。
  Future<void> openSearch(
    WidgetTester tester, {
    ValueNotifier<PlanFilter>? planFilter,
  }) async {
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => SearchPage(
              initialRange: SearchRange.plan,
              planFilter: planFilter,
              onOpenLearning: (_) async {},
              onOpenDiscussion: (_) async {},
              onOpenLearningRedo: (_) async {},
            ),
          ),
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settleFrames(tester, scope);
  }

  Future<void> openPlanSearch(WidgetTester tester) => openSearch(tester);

  Finder keywordField() => find
      .descendant(
        of: find.byType(PlanSearchPanel),
        matching: find.byType(EditableText),
      )
      .first;

  Future<void> searchKeyword(WidgetTester tester, String text) async {
    await tester.enterText(keywordField(), text);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
  }

  /// 把面板里的一项滚进可见范围再点。
  Future<void> tapSheetOption(WidgetTester tester, Key option) async {
    final finder = find.byKey(option);
    final size = tester.view.physicalSize;
    final ratio = tester.view.devicePixelRatio;
    final height = size.height / ratio;
    for (var round = 0; round < 6; round++) {
      final rect = tester.getRect(finder);
      if (rect.top > 80 && rect.bottom < height - 24) break;
      await tester.dragFrom(
        Offset(size.width / ratio / 2, height - 120),
        const Offset(0, -220),
      );
      await tester.pumpAndSettle();
    }
    await tester.tap(finder);
    await tester.pump();
  }

  /// 在事项查找里打开筛选面板并选一项；面板收起之后等重查结束。
  Future<void> choosePlanFilter(WidgetTester tester, Key option) async {
    await tester.tap(find.byKey(const ValueKey('plan-search-filter-entry')));
    await tester.pumpAndSettle();
    await tapSheetOption(tester, option);
    await settleFrames(tester, scope);
  }

  /// 滚到列表底部；接近底部时结果列表自动读下一页，只在需要时往前滚。
  Future<void> scrollTo(WidgetTester tester, String text) async {
    for (var round = 0; round < 30; round++) {
      if (find.text(text).evaluate().isNotEmpty) return;
      await tester.dragFrom(const Offset(195, 700), const Offset(0, -400));
      await settleFrames(tester, scope);
    }
    fail('滚动之后仍未找到：$text');
  }

  testWidgets('关键词命中事项标题与说明，点开结果打开事项详情', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '矩阵求迹练习',
        note: '先写出主对角元素再相加',
      );
      await scope!.testing.tasks.createItem(
        title: '程序设计练习',
        note: '矩阵转置时只交换行列',
      );
      await scope!.testing.tasks.createItem(title: '无关的事项');
    });

    await openPlanSearch(tester);
    // 空查询先给入口提示，不发起查找。
    expect(find.textContaining('按标题与说明查事项'), findsOneWidget);

    await searchKeyword(tester, '矩阵');
    await pumpUntil(tester, find.text('矩阵求迹练习'));
    expect(find.text('程序设计练习'), findsOneWidget);
    expect(find.text('无关的事项'), findsNothing);

    // 没有命中时写这一范围的一句说明；清除之后回到入口提示。
    await searchKeyword(tester, '完全没有出现过的词');
    await pumpUntil(tester, find.text('事项里没有找到‘完全没有出现过的词’'));
    await tester.tap(find.text('清除筛选'));
    await settleFrames(tester, scope);
    expect(find.textContaining('按标题与说明查事项'), findsOneWidget);

    // 点开一条结果：普通事项打开事项详情面板。
    await searchKeyword(tester, '矩阵求迹');
    await pumpUntil(tester, find.text('矩阵求迹练习'));
    await tester.tap(find.text('矩阵求迹练习'));
    await pumpUntil(tester, find.text('完成事项'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('事项筛选在分组与范围切换间保留，“查看全部”延续分组里的全部命中', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final goals = await tester.runAsync(() async {
      final goalA = await scope!.testing.tasks.createGoal(title: '概率论期末');
      final goalB = await scope!.testing.tasks.createGoal(title: '线性代数作业');
      await scope!.testing.tasks.createItem(title: '矩阵练习', goalId: goalA);
      await scope!.testing.tasks.createItem(title: '矩阵特征值', goalId: goalA);
      await scope!.testing.tasks.createItem(title: '矩阵转置练习', goalId: goalB);
      final done = await scope!.testing.tasks.createItem(
        title: '已经做完的矩阵题',
        goalId: goalB,
      );
      await scope!.study.plan.setStatus(done, PlanItemStatus.done);
      await scope!.testing.tasks.createItem(title: '矩阵求逆练习', goalId: goalB);
      await scope!.testing.questions.create(stem: '矩阵的定义', goalId: goalA);
      return (goalA: goalA, goalB: goalB);
    });

    final planFilter = ValueNotifier<PlanFilter>(
      PlanFilter(goalId: goals!.goalA),
    );
    addTearDown(planFilter.dispose);
    await openSearch(tester, planFilter: planFilter);

    // 带着筛选进来：条件行与筛选入口亮起，先列出这个目标下的事项。
    await pumpUntil(tester, find.textContaining('当前筛选：目标：概率论期末'));
    expect(
      tester
          .widget<SearchFilterButton>(
            find.byKey(const ValueKey('plan-search-filter-entry')),
          )
          .active,
      isTrue,
    );
    await searchKeyword(tester, '矩阵');
    await pumpUntil(tester, find.text('矩阵练习'));
    expect(find.text('矩阵特征值'), findsOneWidget);
    expect(find.text('矩阵转置练习'), findsNothing);

    // 切到“全部”：事项组沿用当前目标筛选，题目组不受到事项筛选影响。
    await tester.tap(find.byKey(const ValueKey('search-range-all')));
    await tester.pump();
    await pumpUntil(tester, find.text('事项 · 2'));
    await pumpUntil(tester, find.text('题目 · 1'));
    expect(find.text('题目 · 1'), findsOneWidget);
    expect(find.text('矩阵特征值'), findsOneWidget);
    expect(find.text('矩阵转置练习'), findsNothing);
    // 该组只有两条，不到需要“查看全部”的条数。
    expect(find.byKey(const ValueKey('search-view-all-plan')), findsNothing);

    // 点范围胶囊回到事项：关键词与目标筛选都还在，不受“全部”分组影响。
    await tester.tap(find.byKey(const ValueKey('search-range-plan')));
    await tester.pump();
    await pumpUntil(tester, find.textContaining('当前筛选：目标：概率论期末'));
    expect(find.text('矩阵练习'), findsOneWidget);
    expect(find.text('矩阵转置练习'), findsNothing);
    expect(planFilter.value.goalId, goals.goalA);

    // 清掉事项筛选后全部五条回来；再切“全部”时组名写五条并出现“查看全部”。
    await choosePlanFilter(tester, const ValueKey('plan-filter-clear'));
    await pumpUntil(tester, find.text('矩阵转置练习'));
    expect(find.textContaining('当前筛选：'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('search-range-all')));
    await tester.pump();
    await pumpUntil(tester, find.text('事项 · 5'));
    await tester.tap(find.byKey(const ValueKey('search-view-all-plan')));
    await tester.pump();
    await pumpUntil(tester, find.text('矩阵转置练习'));
    expect(find.text('矩阵求逆练习'), findsOneWidget);
    expect(find.text('矩阵特征值'), findsOneWidget);
    expect(planFilter.value.goalId, isNull);

    // 在事项范围里改到另一个目标：结果只留那个目标下的两条。
    await choosePlanFilter(tester, ValueKey('plan-filter-goal-${goals.goalB}'));
    await pumpUntil(tester, find.textContaining('当前筛选：目标：线性代数作业'));
    await pumpUntil(tester, find.text('矩阵转置练习'));
    expect(find.text('矩阵求逆练习'), findsOneWidget);
    expect(find.text('矩阵练习'), findsNothing);
    expect(find.text('矩阵特征值'), findsNothing);
    expect(planFilter.value.goalId, goals.goalB);

    // 切到题目范围：事项筛选不带过去，关键词仍保留。
    await tester.tap(find.byKey(const ValueKey('search-range-questions')));
    await tester.pump();
    await pumpUntil(tester, find.text('矩阵的定义'));
    expect(
      tester
          .widget<EditableText>(
            find.descendant(
              of: find.byKey(const ValueKey('questions-search-field')),
              matching: find.byType(EditableText),
            ),
          )
          .controller
          .text,
      '矩阵',
    );
    expect(find.text('矩阵转置练习'), findsNothing);
    expect(tester.takeException(), isNull);
    // 前面切换筛选时发出的查找可能还在等索引的查询超时；把这段异步收尾，
    // 避免假异步区在用例结束时仍留着 4 秒定时器。
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
  });

  testWidgets('日期筛选按事项截止时间', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 12);
    final tomorrow = DateTime(now.year, now.month, now.day + 1, 12);
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(title: '今天截止的事项', dueAt: today);
      await scope!.testing.tasks.createItem(title: '明天截止的事项', dueAt: tomorrow);
    });

    await openPlanSearch(tester);
    await choosePlanFilter(tester, const ValueKey('plan-filter-day-today'));
    await pumpUntil(tester, find.text('今天截止的事项'));
    expect(find.text('明天截止的事项'), findsNothing);

    // 改到明天：同一张面板里换一项，列表跟着换。
    await choosePlanFilter(tester, const ValueKey('plan-filter-day-tomorrow'));
    await pumpUntil(tester, find.text('明天截止的事项'));
    expect(find.text('今天截止的事项'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同类命中超过四十条时能继续加载并翻到最早一条', (tester) async {
    final now = DateTime.now();
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      for (var index = 1; index <= 45; index++) {
        await scope!.testing.tasks.createItem(
          title: '分页事项 ${index.toString().padLeft(2, '0')}',
          dueAt: DateTime(now.year, now.month, now.day + index, 12),
        );
      }
    });

    await openPlanSearch(tester);
    await searchKeyword(tester, '分页事项');
    await pumpUntil(tester, find.text('分页事项 45'));
    // 第一页按时间从晚到早，最早的一条要翻到最后一页；滚到底部时自动读下一页。
    expect(find.text('分页事项 01'), findsNothing);

    await scrollTo(tester, '分页事项 01');
    expect(find.text('分页事项 01'), findsOneWidget);
    // 最后一页读完，不再有继续读取的入口。
    expect(find.text('加载更多结果'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('快速改关键词只显示最后一次请求的结果', (tester) async {
    // 注入一份可控制完成顺序的读法：先发起的请求晚回来，页面不能因此回退。
    final pending = <String, Completer<PagedResult<PlanSearchHit>>>{};
    Future<PagedResult<PlanSearchHit>> fakeSearch(
      PlanSearchQuery query, {
      int offset = 0,
    }) {
      final completer = Completer<PagedResult<PlanSearchHit>>();
      pending[query.keyword] = completer;
      return completer.future;
    }

    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final themeMode = ThemePreferenceController.mode();
    addTearDown(themeMode.dispose);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          title: '知新',
          debugShowCheckedModeBanner: false,
          theme: zhixinTheme,
          darkTheme: zhixinDarkTheme,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            forui.FLocalizations.delegate,
          ],
          builder: (context, child) => forui.FTheme(
            data: Theme.brightnessOf(context) == Brightness.light
                ? zhixinForuiTheme
                : zhixinDarkForuiTheme,
            child: forui.FToaster(
              child: AppScope(
                themeAccent: ThemePreferenceController.accent(),
                themeMode: themeMode,
                child: child!,
              ),
            ),
          ),
          home: PlanSearchPanel(search: fakeSearch),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await tester.pump();

    await tester.enterText(keywordField(), '甲');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.enterText(keywordField(), '乙');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(pending.keys, containsAll(['甲', '乙']));

    // 后发起的请求先回来，页面显示乙的结果。
    pending['乙']!.complete(
      PagedResult(
        items: [PlanSearchHit.item(PlanItem(id: 'b', title: '乙的结果'))],
        nextOffset: 1,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('乙的结果'), findsOneWidget);

    // 早发起的请求晚回来，不再覆盖已经显示的最后一次结果。
    pending['甲']!.complete(
      PagedResult(
        items: [PlanSearchHit.item(PlanItem(id: 'a', title: '甲的结果'))],
        nextOffset: 1,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('乙的结果'), findsOneWidget);
    expect(find.text('甲的结果'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('进入页面后自动聚焦，支持防抖实时搜索、清除按钮与展开筛选失焦', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(title: '矩阵求迹练习');
    });

    await openPlanSearch(tester);
    final fieldWrapper = find.byKey(const ValueKey('plan-search-field'));
    final clearButton = find.descendant(
      of: fieldWrapper,
      matching: find.byIcon(FLucideIcons.x),
    );
    expect(
      find.descendant(
        of: fieldWrapper,
        matching: find.byIcon(FLucideIcons.search),
      ),
      findsOneWidget,
    );
    expect(clearButton, findsNothing);
    expect(
      tester.widget<EditableText>(keywordField()).focusNode.hasFocus,
      isTrue,
    );

    await tester.enterText(keywordField(), '矩阵');
    await pumpUntil(tester, find.text('矩阵求迹练习'));
    expect(clearButton, findsOneWidget);

    await tester.tap(clearButton);
    await settleFrames(tester, scope);
    expect(
      tester.widget<EditableText>(keywordField()).controller.text,
      isEmpty,
    );
    expect(clearButton, findsNothing);
    expect(find.textContaining('按标题与说明查事项'), findsOneWidget);

    // 打开筛选面板时收起输入法，键盘不跟面板挤在一起。
    await tester.tap(find.byKey(const ValueKey('plan-search-filter-entry')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(keywordField()).focusNode.hasFocus,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });
}

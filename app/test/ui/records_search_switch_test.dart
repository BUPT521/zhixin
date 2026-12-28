import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/paged_result.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/score.dart';
import 'package:zhixin/domain/models/search.dart';
import 'package:zhixin/ui/features/records_search_panel.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart' show InlineNotice;

import 'workspace_support.dart';

/// 记录查找的快速切换（V10）：先发起的请求晚回来时，页面只保留最后一次
/// 查询的结果，不把旧结果覆盖到新条件上。记录页原本只有范围、翻页、焦点与
/// 语义的界面用例，这一条补在 2026-11-30 的 M2 回归之后。
void main() {
  registerWorkspaceTests();

  SearchEntry entry(String id, String title) {
    return SearchEntry(
      key: 'question/$id',
      hits: [
        EvidenceHit(
          kind: EvidenceKind.question,
          identity: 'question/$id',
          title: title,
          snippet: '$title 的摘要',
          matchedText: title,
          literal: true,
          score: Score.clamp(0.5),
          location: EvidenceLocation(questionId: id),
        ),
      ],
      localRank: 1,
    );
  }

  Future<Finder> mountPanel(
    WidgetTester tester,
    Map<String, Completer<PagedResult<SearchEntry>>> pending,
  ) async {
    Future<PagedResult<SearchEntry>> fakeSearch(
      String query, {
      required EvidenceScope scope,
      required int offset,
      required int pageSize,
      required List<EvidenceHit> semanticHits,
    }) {
      final completer = Completer<PagedResult<SearchEntry>>();
      pending[query] = completer;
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
          home: RecordsSearchPanel(
            onOpenLearning: (_) async {},
            onOpenDiscussion: (_) async {},
            search: fakeSearch,
          ),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await tester.pump();

    return find.descendant(
      of: find.byType(RecordsSearchPanel),
      matching: find.byType(EditableText),
    );
  }

  testWidgets('快速改关键词只显示最后一次请求的结果', (tester) async {
    // 注入一份可控制完成顺序的读法：先发起的请求晚回来，页面不能因此回退。
    final pending = <String, Completer<PagedResult<SearchEntry>>>{};
    final field = await mountPanel(tester, pending);
    await tester.enterText(field, '甲');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.enterText(field, '乙');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(pending.keys, containsAll(['甲', '乙']));

    // 后发起的请求先回来，页面显示乙的结果。
    pending['乙']!.complete(
      PagedResult(items: [entry('b', '乙的结果')], nextOffset: 1),
    );
    // 标题和掌握度随命中一同显示，需要等本页题目读取完成。
    await settle(tester);
    expect(find.text('乙的结果'), findsOneWidget);

    // 早发起的请求晚回来，不再覆盖已经显示的最后一次结果。
    pending['甲']!.complete(
      PagedResult(items: [entry('a', '甲的结果')], nextOffset: 1),
    );
    await tester.pumpAndSettle();
    expect(find.text('乙的结果'), findsOneWidget);
    expect(find.text('甲的结果'), findsNothing);

    // 只移动光标不应覆盖原请求或再次读取第一页。
    final loaded = pending['乙'];
    tester.widget<EditableText>(field).controller.selection =
        const TextSelection.collapsed(offset: 0);
    await tester.pump(const Duration(milliseconds: 300));
    expect(pending['乙'], same(loaded));
    expect(find.text('乙的结果'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('再次查找同一关键词时旧请求的失败提示不会出现在新结果中', (tester) async {
    final pending = <String, Completer<PagedResult<SearchEntry>>>{};
    final field = await mountPanel(tester, pending);
    Future<void> submit(String query) async {
      await tester.enterText(field, query);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
    }

    await submit('甲');
    final first = pending['甲']!;
    await submit('乙');
    await submit('甲');
    expect(pending['甲'], isNot(same(first)));

    first.completeError(StateError('第一次查找失败'));
    pending['乙']!.complete(const PagedResult(items: [], nextOffset: 0));
    await tester.pump();
    pending['甲']!.complete(
      PagedResult(items: [entry('a', '甲的新结果')], nextOffset: 1),
    );
    await settle(tester);
    expect(find.text('甲的新结果'), findsOneWidget);
    expect(find.byType(InlineNotice), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

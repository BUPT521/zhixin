import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/search_service.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/rules/mastery_rules.dart';
import 'package:zhixin/ui/features/records_search_panel.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';

import '../support/ui_harness.dart' show waitFor;
import 'workspace_support.dart';

/// 记录查找的结果行与记录列表一样提供“复查（先不看上次）”。
///
/// 查找结果只带命中，不带记录本身的状态，所以点按之后先读一次记录：有未提交
/// 草稿时改为继续作答，与记录列表“有草稿时不出现复查”的规则一致。
void main() {
  registerWorkspaceTests();

  /// 按真实题干查找，核对原文、更新时间和重查次数。
  RecordsSearchRunner searchFor(VoidCallback onSearch) {
    SearchService service() => scope!.library.search;
    return (
      query, {
      required scope,
      required offset,
      required pageSize,
      required semanticHits,
    }) {
      onSearch();
      return service().searchGroupPage(
        query,
        kind: RecordSearchKind.question,
        scope: scope,
        offset: offset,
        pageSize: pageSize,
        semanticHits: semanticHits,
      );
    };
  }

  /// 建好一条真实记录与题目，供复查点按之后读取它的草稿状态。
  Future<({String conversationId, String questionId})?> createRecord(
    WidgetTester tester,
  ) async {
    return tester.runAsync(() async {
      final conversationId = await scope!.chat.discussion.createConversation(
        title: '二次根式',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '化简二次根式',
      );
      final questionId = await scope!.chat.learning.capture(
        stem: '化简二次根式',
        conversationId: conversationId,
      );
      final attempt = await scope!.chat.learning.openAttempt(questionId);
      await scope!.chat.learning.submit(
        attemptId: attempt.id,
        answerText: '已经作答过一次',
        isCorrect: true,
      );
      return (conversationId: conversationId, questionId: questionId);
    });
  }

  Future<void> openPage(
    WidgetTester tester, {
    RecordsSearchRunner? search,
    Future<void> Function(String questionId)? onOpenLearning,
    Future<void> Function(String questionId)? onOpenFreshAttempt,
  }) async {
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
            onOpenLearning: onOpenLearning ?? (_) async {},
            onOpenDiscussion: (_) async {},
            onOpenFreshAttempt: onOpenFreshAttempt,
            search: search,
          ),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await tester.pump();
  }

  Future<void> search(WidgetTester tester) async {
    final field = find.descendant(
      of: find.byType(RecordsSearchPanel),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '根式');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  testWidgets('从命中行重做后，只更新这一题的评价和复习建议', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late ({String conversationId, String questionId}) ids;
    var opened = '';
    var searches = 0;
    await openPage(
      tester,
      search: searchFor(() => searches++),
      onOpenFreshAttempt: (questionId) async {
        opened = questionId;
        await scope!.chat.learning.setMastery(
          questionId,
          QuestionMastery.mastered,
        );
      },
    );
    ids = (await createRecord(tester))!;
    await search(tester);

    // 命中先显示，批量读完已提交作答和草稿后才允许重做。
    final ready = find.byWidgetPredicate(
      (widget) =>
          widget is ZhixinInteractiveRow && widget.leadingSwipe?.label == '重做',
    );
    await waitFor(tester, ready);
    await waitFor(tester, find.textContaining('建议'));
    expect(ready, findsOneWidget);
    final before = searches;
    await tester.longPress(find.text('化简二次根式'));
    await tester.pumpAndSettle();
    expect(find.text('重做'), findsOneWidget);
    expect(find.text('清空记录'), findsNothing);
    await tester.tap(find.text('重做'));
    await waitFor(tester, find.text('已掌握'));
    await tester.pumpAndSettle();
    expect(opened, ids.questionId);
    expect(find.textContaining('建议'), findsNothing);
    expect(searches, before);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有重做入口时仍能继续作答，返回原行可见新的掌握度', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var opens = 0;
    var searches = 0;
    await openPage(
      tester,
      search: searchFor(() => searches++),
      onOpenLearning: (id) async {
        opens++;
        if (opens == 1) {
          await scope!.chat.learning.setMastery(id, QuestionMastery.basic);
        }
      },
    );
    await createRecord(tester);
    await search(tester);
    await waitFor(tester, find.textContaining('建议'));
    final oldDate = tester.widget<Text>(find.textContaining('建议')).data!;

    await tester.longPress(find.text('化简二次根式'));
    await tester.pumpAndSettle();
    expect(find.text('重做'), findsNothing);
    expect(find.text('继续作答'), findsOneWidget);
    await tester.tap(find.text('继续作答'));
    await waitFor(tester, find.text('基本掌握'));
    // 长按菜单的预览留到收起动画结束，之后只能看见更新后的日期。
    await tester.pumpAndSettle();
    expect(find.textContaining('建议'), findsOneWidget);
    expect(find.text(oldDate), findsNothing);
    // 评价会改变题目更新时间。原文未改时，接着点同一句仍应一次打开。
    final before = searches;
    await tester.tap(find.text('化简二次根式'));
    await settle(tester);
    expect(opens, 2);
    await tester.longPress(find.text('化简二次根式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入本次回答'));
    await settle(tester);
    final selected = scope!.broughtSources.beginSend();
    final source = await tester.runAsync(
      () => scope!.library.search.evidence.repository.currentByIdentity(
        selected.identities.single,
      ),
    );
    expect(selected.sources.values.single!.resolve(source!)?.snippet, '化简二次根式');
    expect(searches, before);
    expect(tester.takeException(), isNull);
  });

  for (final delete in [true, false]) {
    testWidgets('从菜单继续作答后${delete ? '删除题目' : '修改题干'}，返回不再保留失效命中', (
      tester,
    ) async {
      await openPage(
        tester,
        onOpenLearning: (id) async {
          if (delete) {
            await scope!.chat.learning.deleteQuestion(id);
          } else {
            await scope!.chat.learning.updateQuestionContent(id, stem: '计算平方和');
          }
        },
      );
      await createRecord(tester);
      await search(tester);
      await waitFor(tester, find.text('化简二次根式'));
      await tester.longPress(find.text('化简二次根式'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续作答'));
      await settle(tester);
      expect(find.text('化简二次根式'), findsNothing);
      expect(find.textContaining('题目里没有找到‘根式’'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

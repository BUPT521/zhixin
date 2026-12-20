import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/now_widgets.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 今天页的温故区：到期大数字、本轮十格、开始/继续/再来一轮与主动抽查。
void main() {
  registerWorkspaceTests();

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 240; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  /// 不把提示条快进到自动收起，用来断言刚出现的撤销/空结果提示。
  Future<void> settleKeepingToasts(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  testWidgets('空库显示起步动作，新建题目之后首屏换成温故区', (tester) async {
    await openApp(
      tester,
      clock: () => DateTime(2026, 12, 17, 9),
      size: const Size(390, 1400),
    );

    // 空库首屏：没有温故大数字与接着来。
    expect(find.text('先做一件事'), findsOneWidget);
    expect(find.text('拍一道题'), findsOneWidget);
    expect(find.text('导入一份讲义'), findsOneWidget);
    expect(find.text('直接问一个问题'), findsOneWidget);
    expect(find.text('温故'), findsNothing);

    // 收进一道题之后首页订阅带回重读，不需要手动刷新。
    await tester.runAsync(
      () => scope!.testing.questions.create(
        stem: '新收进题库的题',
        nextReviewAt: DateTime(2026, 12, 18),
      ),
    );
    await settle(tester);

    expect(find.text('温故'), findsOneWidget);
    expect(find.text('每轮 10 题'), findsOneWidget);
    expect(find.text('今天的复习做完了'), findsOneWidget);
    expect(find.text('本轮 0 / 10'), findsOneWidget);
    expect(find.widgetWithText(NowPrimaryButton, '主动抽查'), findsOneWidget);
    expect(find.text('先做一件事'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('到期题数、本轮进度与开始、继续、再来一轮随本轮状态变化', (tester) async {
    var now = DateTime(2026, 12, 17, 9);
    await openApp(tester, clock: () => now, size: const Size(390, 1800));

    final ids = (await tester.runAsync(() async {
      final created = <String>[];
      for (var index = 0; index < 3; index++) {
        created.add(
          await scope!.testing.questions.create(
            stem: '复习题 ${index + 1}',
            nextReviewAt: now.subtract(Duration(hours: 3 - index)),
          ),
        );
      }
      return created;
    }))!;
    await settle(tester);

    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-review-count'))).data,
      '3',
    );
    expect(find.text('道待复习'), findsOneWidget);
    expect(find.text('本轮 0 / 10'), findsOneWidget);
    expect(find.widgetWithText(NowPrimaryButton, '开始这一轮'), findsOneWidget);
    expect(find.byType(ZhixinReviewTicks), findsOneWidget);
    expect(find.text('复习题 1'), findsNothing, reason: '到期题不逐个列在今天页');

    // 开始这一轮：队列取当次到期列表，十格仍是 0 / 10。
    await tester.tap(find.byKey(const ValueKey('now-review-primary')));
    await settle(tester);
    var page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.questionId, ids[0]);
    expect(page.reviewQueue, ids);
    expect(page.reviewKind, LearningRoundKind.daily);

    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.text('继续这一轮'), findsOneWidget);
    expect(find.text('本轮 0 / 10'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-review-count'))).data,
      '3',
    );

    // 做完第一题：到期列表里不再有它，本轮已做 1 题，继续时仍带完整本轮题号，
    // 从第一道未做题的索引开始，标题的分母保持整轮长度。
    await tester.runAsync(
      () => scope!.testing.questions.skipReview(ids[0], now),
    );
    await settle(tester);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-review-count'))).data,
      '2',
    );
    expect(find.text('本轮 1 / 10'), findsOneWidget);
    expect(find.text('继续这一轮'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('now-review-primary')));
    await settle(tester);
    page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.reviewQueue, ids);
    expect(page.reviewIndex, 1);
    expect(page.reviewKind, LearningRoundKind.daily);
    expect(find.text('复习 2 / 3'), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);

    // 做完剩下两题：到期为零写“今天的复习做完了”，按钮换成主动抽查。
    await tester.runAsync(() async {
      await scope!.testing.questions.skipReview(ids[1], now);
      await scope!.testing.questions.skipReview(ids[2], now);
    });
    await settle(tester);
    expect(find.text('今天的复习做完了'), findsOneWidget);
    expect(find.text('本轮 3 / 10'), findsOneWidget);
    expect(find.widgetWithText(NowPrimaryButton, '主动抽查'), findsOneWidget);
    expect(find.byType(LearningPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('接着来的本轮草稿保留完整轮次，可跳过且确认后接上下一题', (tester) async {
    final now = DateTime(2026, 12, 17, 9);
    await openApp(tester, clock: () => now, size: const Size(390, 1800));

    final ids = (await tester.runAsync(() async {
      final created = <String>[];
      for (var index = 0; index < 3; index++) {
        created.add(
          await scope!.testing.questions.create(
            stem: '本轮草稿题 ${index + 1}',
            nextReviewAt: now.subtract(Duration(hours: 3 - index)),
          ),
        );
      }
      return created;
    }))!;
    await settle(tester);

    // 开始一轮后回到今天页，再把第一题做完、给第二题留下草稿。
    await tester.tap(find.byKey(const ValueKey('now-review-primary')));
    await settle(tester);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    await tester.runAsync(() async {
      await scope!.testing.questions.skipReview(ids[0], now);
      await scope!.testing.attempts.ensureOpen(ids[1], draftText: '本轮草稿');
    });
    await settle(tester);

    final draftRow = find.byKey(ValueKey('now-continue-draft-${ids[1]}'));
    expect(draftRow, findsOneWidget);
    expect(
      find.descendant(of: draftRow, matching: find.text('本轮第 2 题')),
      findsOneWidget,
    );
    await tester.ensureVisible(draftRow);
    await tester.pumpAndSettle();
    await tester.tap(draftRow);
    await settle(tester);

    var page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.questionId, ids[1]);
    expect(page.reviewQueue, ids);
    expect(page.reviewIndex, 1);
    expect(page.reviewKind, LearningRoundKind.daily);
    expect(find.text('复习 2 / 3'), findsOneWidget);

    // 属于当前每日轮的草稿仍可从菜单跳过；菜单点开之后先收起，不改动状态。
    await tester.tap(
      find.descendant(
        of: find.byType(LearningPage),
        matching: find.byIcon(FLucideIcons.ellipsis),
      ),
    );
    await settle(tester);
    expect(find.text('跳过，24 小时后再出现'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await settle(tester);

    // 确认后按完整队列进入下一题，索引与标题都接着本轮走。
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(tester, find.text('这次没有模型批改，自评和对照参考解法照常可用。'));
    await settle(tester);
    await tester.ensureVisible(find.text('做对了'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('做对了'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitFor(tester, find.text('下一题'));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('learning-primary-action')));
    await settle(tester);

    page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.questionId, ids[2]);
    expect(page.reviewQueue, ids);
    expect(page.reviewIndex, 2);
    expect(find.text('复习 3 / 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本轮做完还有到期题时写再来一轮，重取当前到期列表前 10 个', (tester) async {
    final now = DateTime(2026, 12, 17, 9);
    await openApp(tester, clock: () => now, size: const Size(390, 1800));

    final ids = (await tester.runAsync(() async {
      final created = <String>[];
      for (var index = 0; index < 12; index++) {
        created.add(
          await scope!.testing.questions.create(
            stem: '到期题 ${index + 1}',
            nextReviewAt: now.subtract(Duration(hours: 12 - index)),
          ),
        );
      }
      return created;
    }))!;
    await settle(tester);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-review-count'))).data,
      '12',
    );
    expect(find.text('开始这一轮'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('now-review-primary')));
    await settle(tester);
    var page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.reviewQueue, ids.take(10).toList());
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.text('继续这一轮'), findsOneWidget);

    // 本轮十题做完，还剩两道到期：显示再来一轮，十格 10 / 10。
    await tester.runAsync(() async {
      for (final id in ids.take(10)) {
        await scope!.testing.questions.skipReview(id, now);
      }
    });
    await settle(tester);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('now-review-count'))).data,
      '2',
    );
    expect(find.text('本轮 10 / 10'), findsOneWidget);
    expect(find.widgetWithText(NowPrimaryButton, '再来一轮'), findsOneWidget);

    // 再来一轮只取当前还到期的两道；退出之前，本轮重新从 0 起算。
    await tester.tap(find.byKey(const ValueKey('now-review-primary')));
    await settle(tester);
    page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.reviewQueue, [ids[10], ids[11]]);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.text('本轮 0 / 10'), findsOneWidget);
    expect(find.text('继续这一轮'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('到期为零时主动抽查按目标挑题，空结果给提示', (tester) async {
    final now = DateTime(2026, 12, 17, 9);
    await openApp(tester, clock: () => now, size: const Size(390, 1600));

    final seeded = (await tester.runAsync(() async {
      final math = await scope!.testing.tasks.createGoal(title: '高等数学');
      final linear = await scope!.testing.tasks.createGoal(title: '线性代数');
      final empty = await scope!.testing.tasks.createGoal(title: '还没录题的目标');
      final limit = await scope!.testing.questions.create(
        goalId: math,
        stem: '求极限',
      );
      final rank = await scope!.testing.questions.create(
        goalId: linear,
        stem: '求矩阵的秩',
      );
      await scope!.testing.questions.setTags(limit, ['极限']);
      await scope!.testing.questions.setTags(rank, ['矩阵']);
      return (
        math: math,
        linear: linear,
        empty: empty,
        limit: limit,
        rank: rank,
      );
    }))!;
    await settle(tester);
    expect(find.text('今天的复习做完了'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('now-review-primary')));
    await settle(tester);
    expect(find.text('主动抽查'), findsWidgets);
    expect(find.text('全部目标'), findsOneWidget);
    expect(find.text('高等数学'), findsOneWidget);
    expect(find.text('线性代数'), findsOneWidget);
    expect(find.text('还没录题的目标'), findsOneWidget);

    // 选高等数学并确认：只抽这门课下的题。
    await tester.tap(find.byKey(ValueKey('active-review-goal-${seeded.math}')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('active-review-confirm')));
    await settle(tester);

    final page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.questionId, seeded.limit);
    expect(page.reviewQueue, [seeded.limit]);
    expect(page.reviewKind, LearningRoundKind.active);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);

    // 选一个还没有题的目标：提示没有符合条件的题目，不进入题目页。
    await tester.tap(find.byKey(const ValueKey('now-review-primary')));
    await settle(tester);
    await tester.tap(
      find.byKey(ValueKey('active-review-goal-${seeded.empty}')),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('active-review-confirm')));
    await settleKeepingToasts(tester);
    expect(find.text('没有符合条件的题目，换个目标再试。'), findsOneWidget);
    expect(find.byType(LearningPage), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

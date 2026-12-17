import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/features/all_items_page.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/plan_page.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 今天页按《界面重设计方案》4.1 节的完整布局与交互：空库起步、常驻输入条、
/// 接着来三类入口、快到期事项完成撤销、全部事项入口、宽屏两栏与大字号。
void main() {
  registerWorkspaceTests();

  /// 不断言提示条自动收起的等待：用于完成事项后马上点撤销。
  Future<void> settleKeepingToasts(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  testWidgets('空库首屏只给三条起步动作与常驻输入条，直接问一个问题聚焦输入条', (tester) async {
    await openApp(
      tester,
      clock: () => DateTime(2026, 12, 17, 9),
      size: const Size(390, 1400),
    );

    expect(find.text('先做一件事'), findsOneWidget);
    expect(find.byKey(const ValueKey('now-start-photo')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-start-import')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-start-ask')), findsOneWidget);
    expect(find.text('温故'), findsNothing);
    expect(find.text('今日投入'), findsNothing);
    expect(find.text('接着来'), findsNothing);
    expect(find.text('快到期的事项'), findsNothing);
    expect(find.byKey(const ValueKey('now-review-count')), findsNothing);

    // 输入条占位、加号抽屉与相机；未登录时在输入条上方有一句说明。
    expect(find.text('知新：问点什么，或拍一道题'), findsOneWidget);
    expect(find.byKey(const ValueKey('now-composer-add')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-composer-camera')), findsOneWidget);
    expect(find.text('未登录，提问会先保存，登录后发送'), findsOneWidget);

    // 点“直接问一个问题”：焦点落到输入条。
    await tester.tap(find.byKey(const ValueKey('now-start-ask')));
    await tester.pump();
    final input = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('now-composer-input')),
        matching: find.byType(EditableText),
      ),
    );
    expect(input.focusNode.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('输入条加号打开附件抽屉，写字的输入条右侧换成发送', (tester) async {
    await openApp(
      tester,
      clock: () => DateTime(2026, 12, 17, 9),
      size: const Size(390, 1400),
    );

    await tester.tap(find.byKey(const ValueKey('now-composer-add')));
    await settle(tester);
    expect(find.text('添加内容'), findsOneWidget);
    expect(find.text('拍摄照片'), findsOneWidget);
    expect(find.text('从相册选择'), findsOneWidget);
    expect(find.text('从文件选择'), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);

    final input = find.descendant(
      of: find.byKey(const ValueKey('now-composer-input')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(input, '一加一等于几');
    await tester.pump();
    expect(find.byKey(const ValueKey('now-composer-send')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-composer-camera')), findsNothing);
    expect(find.bySemanticsLabel('发送'), findsOneWidget);

    await tester.enterText(input, '');
    await tester.pump();
    expect(find.byKey(const ValueKey('now-composer-camera')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-composer-send')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('接着来按最近时间混排草稿、材料续读与讨论，各行点按进入对应页面', (tester) async {
    var now = DateTime(2026, 12, 17, 20);
    await openApp(tester, clock: () => now, size: const Size(390, 2000));

    final seeded = (await tester.runAsync(() async {
      now = DateTime(2026, 12, 17, 17);
      final conversationId = await scope!.testing.conversations.create(
        title: '泰勒展开的余项为什么要这样写',
      );
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '余项为什么要这样写',
      );
      await scope!.testing.questions.create(
        conversationId: conversationId,
        stem: '讨论里的题',
      );

      now = DateTime(2026, 12, 16, 19);
      final materialId = await scope!.testing.materials.create(
        title: '高等数学讲义（同济七版摘录）',
        totalPages: 120,
      );
      await scope!.testing.materials.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '第一页',
      );
      await scope!.testing.materials.addPage(
        materialId: materialId,
        pageNo: 41,
        content: '第四十一页',
      );
      await scope!.library.material.markRead(materialId, 41);

      now = DateTime(2026, 12, 17, 20);
      final draftQuestion = await scope!.testing.questions.create(
        stem: '求 ∫₀¹ x·eˣ dx',
      );
      await scope!.testing.attempts.ensureOpen(
        draftQuestion,
        draftText: '先写到这里',
      );
      return (
        conversationId: conversationId,
        materialId: materialId,
        draftQuestion: draftQuestion,
      );
    }))!;
    await settle(tester);

    final nowPage = find.byType(NowPage);
    final draftKey = ValueKey('now-continue-draft-${seeded.draftQuestion}');
    final materialKey = ValueKey('now-continue-material-${seeded.materialId}');
    final discussionKey = ValueKey(
      'now-continue-discussion-${seeded.conversationId}',
    );
    expect(find.byKey(draftKey), findsOneWidget);
    expect(find.byKey(materialKey), findsOneWidget);
    expect(find.byKey(discussionKey), findsOneWidget);

    // 草稿：题干、最近时间与提醒色状态；材料：书名、页码与“昨天读到”；
    // 讨论：标题、关联题数与最后时间。
    expect(find.text('求 ∫₀¹ x·eˣ dx'), findsOneWidget);
    expect(find.text('草稿未提交'), findsOneWidget);
    expect(find.text('高等数学讲义（同济七版摘录）'), findsOneWidget);
    expect(find.text('昨天读到'), findsOneWidget);
    expect(find.text('第 41 / 120 页'), findsOneWidget);
    expect(find.text('泰勒展开的余项为什么要这样写'), findsOneWidget);
    expect(find.text('1 道题'), findsOneWidget);
    expect(find.text('3 小时前'), findsOneWidget);
    expect(
      find.descendant(of: nowPage, matching: find.text('讨论')),
      findsOneWidget,
    );

    // 最近时间倒序：草稿 → 讨论 → 材料。
    final draftTop = tester.getTopLeft(find.byKey(draftKey)).dy;
    final discussionTop = tester.getTopLeft(find.byKey(discussionKey)).dy;
    final materialTop = tester.getTopLeft(find.byKey(materialKey)).dy;
    expect(draftTop, lessThan(discussionTop));
    expect(discussionTop, lessThan(materialTop));

    // 草稿进入题目页；本轮没开始时不带“本轮第 N 题”。
    await tester.tap(find.byKey(draftKey));
    await settle(tester);
    var page = tester.widget<LearningPage>(find.byType(LearningPage));
    expect(page.questionId, seeded.draftQuestion);
    expect(page.reviewMode, isTrue);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);

    // 材料续读进入材料页。
    await tester.tap(find.byKey(materialKey));
    await settle(tester);
    expect(find.byType(MaterialDetailPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);

    // 讨论进入讨论页。
    await tester.tap(find.byKey(discussionKey));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('快到期的事项最多三条，圈选完成出撤销，行点开详情，全部事项入口可用', (tester) async {
    await openApp(
      tester,
      clock: () => DateTime(2026, 12, 17, 9),
      size: const Size(390, 2000),
    );

    final seeded = (await tester.runAsync(() async {
      final goalId = await scope!.testing.tasks.createGoal(title: '高等数学');
      final overdue = await scope!.testing.tasks.createItem(
        title: '复习第三章例题 3.4 至 3.9',
        goalId: goalId,
        estimatedMinutes: 40,
        dueAt: DateTime(2026, 12, 16, 21),
      );
      final today = await scope!.testing.tasks.createItem(
        title: '整理矩阵的秩',
        goalId: goalId,
        dueAt: DateTime(2026, 12, 17, 23),
      );
      await scope!.testing.tasks.createItem(
        title: '做课后题',
        dueAt: DateTime(2026, 12, 18, 12),
      );
      final thirdDay = await scope!.testing.tasks.createItem(
        title: '三天后回顾',
        dueAt: DateTime(2026, 12, 20, 12),
      );
      final tooFar = await scope!.testing.tasks.createItem(
        title: '四天后的事',
        dueAt: DateTime(2026, 12, 21, 9),
      );
      final noDue = await scope!.testing.tasks.createItem(title: '不设截止的事');
      final done = await scope!.testing.tasks.createItem(
        title: '已经做完的事',
        status: PlanItemStatus.done,
        dueAt: DateTime(2026, 12, 17, 9),
      );
      return (
        goalId: goalId,
        overdue: overdue,
        today: today,
        thirdDay: thirdDay,
        tooFar: tooFar,
        noDue: noDue,
        done: done,
      );
    }))!;
    await settle(tester);

    expect(find.text('快到期的事项'), findsOneWidget);
    expect(find.byKey(const ValueKey('now-all-items')), findsOneWidget);
    expect(find.text('复习第三章例题 3.4 至 3.9'), findsOneWidget);
    expect(find.text('整理矩阵的秩'), findsOneWidget);
    expect(find.text('做课后题'), findsOneWidget);
    expect(find.text('三天后回顾'), findsNothing, reason: '今天页最多三条');
    expect(find.text('四天后的事'), findsNothing);
    expect(find.text('不设截止的事'), findsNothing);
    expect(find.text('已经做完的事'), findsNothing);
    expect(find.text('高等数学'), findsNWidgets(2), reason: '前两行都属于这个目标');
    expect(find.text('预计 40 分钟'), findsOneWidget);
    expect(find.text('已过期 1 天'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(NowPage), matching: find.text('今天')),
      findsOneWidget,
      reason: '底栏也有“今天”，这里只认事项行的截止说法',
    );
    expect(find.text('明天'), findsOneWidget);

    // 逾期的正文与截止说法都用正文色加粗。
    final overdueTitle = tester.widget<Text>(find.text('复习第三章例题 3.4 至 3.9'));
    expect(overdueTitle.style?.fontWeight, FontWeight.w600);
    final overdueLabel = tester.widget<Text>(find.text('已过期 1 天'));
    expect(overdueLabel.style?.fontWeight, FontWeight.w600);

    // 点圆圈完成：行收起，出“已完成”与撤销；撤销之后回到列表。
    await tester.tap(
      find.byKey(ValueKey('now-plan-complete-${seeded.overdue}')),
    );
    await settleKeepingToasts(tester);
    expect(find.text('复习第三章例题 3.4 至 3.9'), findsNothing);
    expect(find.text('已完成「复习第三章例题 3.4 至 3.9」'), findsOneWidget);
    expect(find.text('撤销'), findsOneWidget);
    expect(
      (await tester.runAsync(() => scope!.testing.tasks.byId(seeded.overdue)))!
          .status,
      PlanItemStatus.done,
    );
    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(find.text('复习第三章例题 3.4 至 3.9'), findsOneWidget);
    expect(
      (await tester.runAsync(() => scope!.testing.tasks.byId(seeded.overdue)))!
          .status,
      PlanItemStatus.todo,
    );

    // 行点按进入事项详情。
    await tester.tap(find.byKey(ValueKey('now-plan-item-${seeded.today}')));
    await settle(tester);
    expect(find.byType(PlanPage), findsOneWidget);
    // 点行先打开事项操作面板；收起面板后仍留在事项详情，再返回今天页。
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(PlanPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);

    // 右侧“全部事项”进入全部事项页。
    await tester.tap(find.byKey(const ValueKey('now-all-items')));
    await settle(tester);
    expect(find.byType(AllItemsPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏时今天页分两栏：左温故与时间条，右接着来与事项', (tester) async {
    await openApp(
      tester,
      clock: () => DateTime(2026, 12, 17, 9),
      size: const Size(900, 1200),
    );
    await tester.runAsync(() async {
      await scope!.testing.questions.create(
        stem: '到期题',
        nextReviewAt: DateTime(2026, 12, 17, 8),
      );
      await scope!.testing.conversations.create(title: '左侧之外的讨论');
      await scope!.testing.tasks.createItem(
        title: '明天要交的事项',
        dueAt: DateTime(2026, 12, 18, 9),
      );
    });
    await settle(tester);

    final left = find.byKey(const ValueKey('now-column-left'));
    final right = find.byKey(const ValueKey('now-column-right'));
    expect(left, findsOneWidget);
    expect(right, findsOneWidget);
    final leftRect = tester.getRect(left);
    final rightRect = tester.getRect(right);
    expect(leftRect.right, lessThan(rightRect.left));
    expect(rightRect.top, lessThan(leftRect.bottom));
    // 右栏从“接着来”开始：它比左栏底部的时间条更靠上。
    expect(
      tester.getTopLeft(find.text('接着来')).dy,
      lessThan(tester.getTopLeft(find.text('今日投入')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('单栏窄屏与大字号下不溢出', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await openApp(
      tester,
      clock: () => DateTime(2026, 12, 17, 9),
      size: const Size(390, 844),
    );
    await tester.runAsync(() async {
      final due = await scope!.testing.questions.create(
        stem: '到期题',
        nextReviewAt: DateTime(2026, 12, 17, 8),
      );
      await scope!.testing.attempts.ensureOpen(due, draftText: '写了一半');
      await scope!.testing.materials.create(title: '一页讲义', totalPages: 5);
      await scope!.testing.tasks.createItem(
        title: '复习第三章例题',
        estimatedMinutes: 40,
        dueAt: DateTime(2026, 12, 16, 9),
      );
    });
    await settle(tester);

    expect(find.byKey(const ValueKey('now-column-left')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-column-right')), findsNothing);
    expect(find.byKey(const ValueKey('now-review-count')), findsOneWidget);
    expect(find.text('复习第三章例题'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

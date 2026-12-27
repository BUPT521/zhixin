import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/application/plan_service.dart';
import 'package:zhixin/data/repository/link_repository.dart' as links;
import 'package:zhixin/domain/models/material.dart' show MaterialSourceKind;
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/plan_actions.dart';
import 'package:zhixin/ui/features/plan_entry.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 从待办打开下一步：首屏不再有独立详情页（ADR-0153），读到关联题目就进题目页，
/// 否则把操作面板直接摆在原处；这条路径上的失败只提示，不改待办与记录。
void main() {
  registerWorkspaceTests();

  late GlobalKey<NavigatorState> navigator;
  PlanItem? item;
  String? opened;

  setUp(() {
    navigator = GlobalKey<NavigatorState>();
    item = null;
    opened = null;
  });

  Future<void> openScope(WidgetTester tester) async {
    useFakeSecureStorage();
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(420, 1200),
    );
  }

  Future<void> pushHost(
    WidgetTester tester,
    Map<String, Future<void> Function(BuildContext)> actions,
  ) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => _ActionsHost(actions: actions)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> settlePlan(WidgetTester tester) async {
    await settleFrames(tester, scope, rounds: 8);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  Future<PlanItem?> readItem(WidgetTester tester, String id) =>
      tester.runAsync<PlanItem?>(() => scope!.testing.tasks.byId(id));

  Finder titleField() => find.descendant(
    of: find.widgetWithText(forui.FTextField, '待办名称'),
    matching: find.byType(EditableText),
  );

  testWidgets('关联待办行尾可以编辑，点按已完成的原题再返回仍可恢复', (tester) async {
    await openApp(tester, size: const Size(320, 1024));
    final seed = (await tester.runAsync(() async {
      final q = await scope!.testing.questions.create(stem: '求条件概率');
      final id = await scope!.testing.tasks.createItem(
        title: '核对题目中的条件',
        questionId: q,
        startAt: DateTime(2027, 1, 2),
      );
      await scope!.testing.tasks.createItem(title: '另一项安排');
      return (q: q, id: id);
    }))!;
    final row = find.byKey(ValueKey('now-todo-${seed.id}'));
    await waitFor(tester, row);
    await settlePlan(tester);
    final more = find.descendant(
      of: row,
      matching: find.byType(ZhixinIconButton),
    );
    await tester.tap(more);
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑待办'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(titleField()).controller.text,
      '核对题目中的条件',
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('now-todo-complete-${seed.id}')));
    await settle(tester);

    final completed = find.byKey(const ValueKey('now-todo-completed'));
    await waitFor(tester, completed);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await settlePlan(tester);
    final add = find.byKey(const ValueKey('now-todo-add'));
    expect(tester.getRect(completed).overlaps(tester.getRect(add)), isFalse);
    expect(
      tester.getRect(completed).overlaps(tester.getRect(find.text('待办'))),
      isFalse,
    );
    await preview(tester, 'todo-narrow');
    expect(tester.takeException(), isNull);
    await tester.tap(completed);
    final saved = find.byKey(ValueKey('completed-todo-${seed.id}'));
    await waitFor(tester, saved);
    await tester.pumpAndSettle();
    await preview(tester, 'completed-todo-narrow');
    expect(tester.takeException(), isNull);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    tester.platformDispatcher.clearPlatformBrightnessTestValue();
    await settlePlan(tester);
    await tester.tap(
      find.descendant(of: saved, matching: find.text('核对题目中的条件')),
    );
    await settle(tester);
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      seed.q,
    );
    Navigator.of(tester.element(find.byType(LearningPage))).pop();
    await settle(tester);
    expect(saved, findsOneWidget);
    expect((await readItem(tester, seed.id))!.done, isTrue);
    await tester.tap(find.byKey(ValueKey('restore-todo-${seed.id}')));
    await settle(tester);
    final restored = (await readItem(tester, seed.id))!;
    expect(restored.open, isTrue);
    expect(restored.questionId, seed.q);
    expect(restored.startAt, DateTime(2027, 1, 2));
    expect(row, findsOneWidget);
    expect(completed, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('待办没有关联题目与再也找不到这两条都由提示说明', (tester) async {
    await openScope(tester);
    await pushHost(tester, {
      '打开待办': (context) =>
          openPlanItem(context, const PlanItem(id: 'p1', title: '整理错题')),
      '按编号打开': (context) => openPlanDetail(context, 'missing-item'),
    });

    await tester.tap(find.text('打开待办'));
    await settlePlan(tester);
    expect(find.text('这条待办还没有关联题目'), findsOneWidget);
    expect(find.text('打开待办'), findsOneWidget, reason: '不跳转，仍停在原处');

    await tester.tap(find.text('按编号打开'));
    await settlePlan(tester);
    expect(find.text('未找到该待办，可能已被删除。'), findsOneWidget);
    expect(find.text('编辑待办'), findsNothing, reason: '找不到时不开操作面板');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('目标还未同步的待办保留关联，不能用录题替换', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '待同步题目',
        questionId: 'not-yet-synced',
      ),
    ))!;
    await pushHost(tester, {'查看': (context) => openPlanDetail(context, id)});
    await tester.tap(find.text('查看'));
    await settlePlan(tester);
    expect(find.text('关联内容暂时无法打开'), findsOneWidget);
    expect(find.text('贴一道题'), findsNothing);
    expect(find.text('回到原题'), findsNothing);
    expect(find.text('完成待办'), findsOneWidget);
  });

  testWidgets('待办关联的多道题和材料可以分别打开，取消选择或原记录变化不会打开别项', (tester) async {
    await openScope(tester);
    final seed = (await tester.runAsync(() async {
      final data = scope!.testing;
      final q1 = await data.questions.create(stem: '试求两个条件的交集');
      final q2 = await data.questions.create(title: '计算条件概率', stem: '试求指定的概率');
      final material = await data.materials.create(
        title: '条件概率讲义',
        kind: MaterialSourceKind.docx,
        totalPages: 2,
      );
      await data.materials.addPage(
        materialId: material,
        pageNo: 1,
        content: '第一页',
      );
      final page = await data.materials.addPage(
        materialId: material,
        pageNo: 2,
        content: '计算的条件',
      );
      final id = await data.tasks.createItem(title: '核对原文', questionId: q1);
      await scope!.study.plan.transactions.run((txn) async {
        await links.putLink(txn, 'about', 'plan_item', id, 'question', q2);
        await links.putLink(
          txn,
          'about',
          'plan_item',
          id,
          'material_page',
          page,
        );
      });
      return (id: id, q2: q2, material: material);
    }))!;
    final linked = (await readItem(tester, seed.id))!;
    await pushHost(tester, {'查看': (context) => openPlanItem(context, linked)});
    Future<void> choose() async {
      await tester.tap(find.text('查看'));
      await settlePlan(tester);
      expect(find.text('试求两个条件的交集'), findsOneWidget);
      expect(find.text('计算条件概率'), findsOneWidget);
      expect(find.text('条件概率讲义'), findsOneWidget);
      expect(find.text('材料 · 第 2 个片段'), findsOneWidget);
    }

    await choose();
    navigator.currentState!.pop();
    await settlePlan(tester);
    expect(find.byType(LearningPage), findsNothing);
    await choose();
    await tester.tap(find.text('计算条件概率'));
    await settlePlan(tester);
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      seed.q2,
    );
    navigator.currentState!.pop();
    await settlePlan(tester);
    await choose();
    await tester.tap(find.text('条件概率讲义'));
    await settlePlan(tester);
    expect(
      tester
          .widget<MaterialDetailPage>(find.byType(MaterialDetailPage))
          .materialId,
      seed.material,
    );
    expect(
      tester
          .widget<MaterialDetailPage>(find.byType(MaterialDetailPage))
          .pageFrom,
      2,
    );
    navigator.currentState!.pop();
    await settlePlan(tester);
    await choose();
    await tester.runAsync(() => scope!.testing.tasks.deleteItem(seed.id));
    await tester.tap(find.text('计算条件概率'));
    await settlePlan(tester);
    expect(find.byType(LearningPage), findsNothing);
    expect(find.byType(MaterialDetailPage), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('按编号打开待办读到之后原地给出操作面板', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '整理错题',
        startAt: DateTime(2026, 11, 12),
      ),
    ))!;
    await pushHost(tester, {'按编号打开': (context) => openPlanDetail(context, id)});

    await tester.tap(find.text('按编号打开'));
    await settlePlan(tester);
    expect(find.text('整理错题'), findsOneWidget);
    expect(find.text('待办'), findsOneWidget, reason: '面板上的状态标签');
    expect(find.text('开始于 11月12日'), findsOneWidget);
    // 没有关联题目：给“贴一道题”，不给“回到原题”。
    expect(find.text('贴一道题'), findsOneWidget);
    expect(find.text('回到原题'), findsNothing);
    expect(find.text('完成待办'), findsOneWidget);
    expect(find.text('编辑待办'), findsOneWidget);
    expect(find.text('删除待办'), findsOneWidget);

    // 面板上的“贴一道题”打开录题对话框；取消之后题目与待办都没有改动。
    await tester.tap(find.text('贴一道题'));
    await tester.pumpAndSettle();
    expect(find.text('题干'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await settlePlan(tester);
    expect(
      await tester.runAsync(() => scope!.testing.tasks.items()),
      hasLength(1),
    );

    final kept = await readItem(tester, id);
    expect(kept!.status, PlanItemStatus.todo);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('读取待办详情失败时提示，并说明待办与学习记录没有改动', (tester) async {
    await openScope(tester);
    final current = scope!.services;
    scope!.testing.replaceServices(
      AppServices(
        chat: current.chat,
        study: StudyServices(
          plan: _FailingPlan(current.study.plan),
          continueLast: current.study.continueLast,
        ),
        library: current.library,
        memory: current.memory,
        settings: current.settings,
        data: current.data,
        account: current.account,
      ),
    );
    await pushHost(tester, {
      '按编号打开': (context) => openPlanDetail(context, 'p1'),
    });

    await tester.tap(find.text('按编号打开'));
    await settlePlan(tester);
    expect(find.text('读取待办详情没有完成。'), findsOneWidget);
    expect(find.text('编辑待办'), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('关联题目的待办面板给回到原题，点按走页面注入的打开入口', (tester) async {
    await openScope(tester);
    final questionId = (await tester.runAsync(
      () => scope!.testing.questions.create(stem: '求条件概率'),
    ))!;
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '再练一次',
        questionId: questionId,
      ),
    ))!;
    item = await readItem(tester, id);
    await pushHost(tester, {
      '打开面板': (context) => PlanActions(
        context: context,
        openStudy: (_, it) async => opened = it.id,
        redo: (_, it) async => opened = 'redo:${it.id}',
        captureForItem: (_, it) async => opened = 'capture:${it.id}',
      ).openItem(item!),
    });

    await tester.tap(find.text('打开面板'));
    await settlePlan(tester);
    expect(find.text('回到原题'), findsOneWidget);
    expect(find.text('贴一道题'), findsNothing, reason: '已经关联题目');
    expect(find.text('重做'), findsNothing, reason: '还没有提交过的作答');

    await tester.tap(find.text('回到原题'));
    await settlePlan(tester);
    expect(opened, id);
    expect(find.text('编辑待办'), findsNothing, reason: '面板已收起');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('提交过且没有未完成作答时面板给复查，点按走重做入口', (tester) async {
    await openScope(tester);
    final questionId = (await tester.runAsync(
      () => scope!.testing.questions.create(stem: '求条件概率'),
    ))!;
    await tester.runAsync(() async {
      final attempt = await scope!.chat.learning.openAttempt(questionId);
      await scope!.chat.learning.submit(
        attemptId: attempt.id,
        answerText: '先算条件概率',
        isCorrect: true,
      );
    });
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '再练一次',
        questionId: questionId,
      ),
    ))!;
    item = await readItem(tester, id);
    await pushHost(tester, {
      '打开面板': (context) => PlanActions(
        context: context,
        openStudy: (_, it) async => opened = it.id,
        redo: (_, it) async => opened = 'redo:${it.id}',
        captureForItem: (_, it) async => opened = 'capture:${it.id}',
      ).openItem(item!),
    });

    await tester.tap(find.text('打开面板'));
    await settlePlan(tester);
    expect(find.text('重做'), findsOneWidget);
    await tester.tap(find.text('重做'));
    await settlePlan(tester);
    expect(opened, 'redo:$id');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('未关联题目的待办面板给贴一道题，点按走录题入口', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '整理错题'),
    ))!;
    item = await readItem(tester, id);
    await pushHost(tester, {
      '打开面板': (context) => PlanActions(
        context: context,
        openStudy: (_, it) async => opened = it.id,
        redo: (_, it) async => opened = 'redo:${it.id}',
        captureForItem: (_, it) async => opened = 'capture:${it.id}',
      ).openItem(item!),
    });

    await tester.tap(find.text('打开面板'));
    await settlePlan(tester);
    expect(find.text('贴一道题'), findsOneWidget);
    expect(find.text('回到原题'), findsNothing);

    await tester.tap(find.text('贴一道题'));
    await settlePlan(tester);
    expect(opened, 'capture:$id');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('读取复查状态失败时仍打开面板，并说明没读到的原因', (tester) async {
    await openScope(tester);
    final questionId = (await tester.runAsync(
      () => scope!.testing.questions.create(stem: '求条件概率'),
    ))!;
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '再练一次',
        questionId: questionId,
      ),
    ))!;
    // 读取这道题时失败：面板照常打开，只是不再给“复查”。
    final current = scope!.services;
    scope!.testing.replaceServices(
      AppServices(
        chat: ChatServices(
          discussion: current.chat.discussion,
          learning: _FailingLearning(current.chat.learning),
          context: current.chat.context,
        ),
        study: current.study,
        library: current.library,
        memory: current.memory,
        settings: current.settings,
        data: current.data,
        account: current.account,
      ),
    );
    item = await readItem(tester, id);
    expect(item!.questionId, questionId);
    await pushHost(tester, {
      '打开面板': (context) => PlanActions(
        context: context,
        openStudy: (_, it) async => opened = it.id,
        redo: (_, it) async => opened = 'redo:${it.id}',
        captureForItem: (_, it) async => opened = 'capture:${it.id}',
      ).openItem(item!),
    });

    await tester.tap(find.text('打开面板'));
    await settlePlan(tester);
    expect(find.text('读取重做状态没有完成。'), findsOneWidget);
    expect(find.text('回到原题'), findsOneWidget, reason: '读不到复查状态也照常给面板');
    expect(find.text('重做'), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('待办面板上可以完成、恢复、改名与删除', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '整理错题',
        startAt: DateTime(2026, 11, 12).toUtc(),
      ),
    ))!;
    item = await readItem(tester, id);
    await pushHost(tester, {
      '打开面板': (context) => PlanActions(
        context: context,
        openStudy: (_, _) async {},
        redo: (_, _) async {},
        captureForItem: (_, _) async {},
      ).openItem(item!),
    });

    await tester.tap(find.text('打开面板'));
    await settlePlan(tester);
    expect(find.text('开始于 11月12日 00:00'), findsOneWidget);
    await tester.tap(find.text('完成待办'));
    await settlePlan(tester);
    expect((await readItem(tester, id))!.status, PlanItemStatus.done);
    await clearToasts(tester);

    item = await readItem(tester, id);
    await tester.tap(find.text('打开面板'));
    await settlePlan(tester);
    expect(find.text('恢复待办'), findsOneWidget);
    await tester.tap(find.text('恢复待办'));
    await settlePlan(tester);
    expect((await readItem(tester, id))!.status, PlanItemStatus.todo);
    await clearToasts(tester);

    item = await readItem(tester, id);
    await tester.tap(find.text('打开面板'));
    await settlePlan(tester);
    await tester.tap(find.text('编辑待办'));
    await tester.pumpAndSettle();
    await tester.enterText(titleField(), '整理第三章');
    await tester.tap(find.text('保存'));
    await settlePlan(tester);
    expect((await readItem(tester, id))!.title, '整理第三章');
    await clearToasts(tester);

    item = await readItem(tester, id);
    await tester.tap(find.text('打开面板'));
    await settlePlan(tester);
    await tester.tap(find.text('删除待办'));
    await tester.pumpAndSettle();
    expect(find.text('删除「整理第三章」'), findsOneWidget);
    await tester.tap(find.text('删除').last);
    await settlePlan(tester);
    expect(await readItem(tester, id), isNull);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('关联题目的待办从编号入口点回到原题就打开学习页', (tester) async {
    await openScope(tester);
    final questionId = (await tester.runAsync(
      () => scope!.testing.questions.create(stem: '求条件概率'),
    ))!;
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '再练一次',
        questionId: questionId,
      ),
    ))!;
    await pushHost(tester, {'按编号打开': (context) => openPlanDetail(context, id)});

    await tester.tap(find.text('按编号打开'));
    await settlePlan(tester);
    await tester.tap(find.text('回到原题'));
    await settlePlan(tester);

    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('求条件概率'), findsWidgets, reason: '学习页读到这道题的题干');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('提交过且没有未完成作答的待办从编号入口可以复查', (tester) async {
    await openScope(tester);
    final questionId = (await tester.runAsync(
      () => scope!.testing.questions.create(stem: '求条件概率'),
    ))!;
    await tester.runAsync(() async {
      final attempt = await scope!.chat.learning.openAttempt(questionId);
      await scope!.chat.learning.submit(
        attemptId: attempt.id,
        answerText: '先算条件概率',
        isCorrect: true,
      );
    });
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '再练一次',
        questionId: questionId,
      ),
    ))!;
    await pushHost(tester, {'按编号打开': (context) => openPlanDetail(context, id)});

    await tester.tap(find.text('按编号打开'));
    await settlePlan(tester);
    await tester.tap(find.text('重做'));
    await settlePlan(tester);

    expect(find.byType(LearningPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('未关联题目的待办可以贴一道题，保存后直接进题目页并关联', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '整理错题'),
    ))!;
    await pushHost(tester, {'按编号打开': (context) => openPlanDetail(context, id)});

    await tester.tap(find.text('按编号打开'));
    await settlePlan(tester);
    await tester.tap(find.text('贴一道题'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.widgetWithText(forui.FTextField, '题干'),
        matching: find.byType(EditableText),
      ),
      '求条件概率',
    );
    await tester.tap(find.text('保存'));
    await settlePlan(tester);

    expect(find.byType(LearningPage), findsOneWidget);
    final linked = await readItem(tester, id);
    expect(linked!.questionId, isNotNull, reason: '录进来的题目挂在待办上');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}

/// 动作宿主：每个按钮跑一条从待办打开下一步的动作。
class _ActionsHost extends StatelessWidget {
  const _ActionsHost({required this.actions});

  final Map<String, Future<void> Function(BuildContext)> actions;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final entry in actions.entries)
                forui.FButton(
                  onPress: () => unawaited(entry.value(context)),
                  child: Text(entry.key),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 待办详情读取失败时的替身：只让按编号读取抛错，其余照常走真实服务。
class _FailingPlan extends PlanService {
  _FailingPlan(PlanService inner)
    : super(
        tasks: inner.tasks,
        runtime: inner.runtime,
        transactions: inner.transactions,
        receipts: inner.receipts,
      );

  @override
  Future<PlanItem?> itemById(String id) async => throw StateError('本机读取失败');
}

/// 题目读取失败时的替身：只有读取这一道题的方法抛错，其余照常走真实服务。
class _FailingLearning extends LearningService {
  _FailingLearning(LearningService inner)
    : super(
        questions: inner.questions,
        attempts: inner.attempts,
        conversations: inner.conversations,
        memories: inner.memories,
        receipts: inner.receipts,
        tasks: inner.tasks,
        ai: inner.ai,
        context: inner.context,
        runtime: inner.runtime,
        transactions: inner.transactions,
      );

  @override
  Future<QuestionView> loadQuestion(String questionId) async =>
      throw StateError('本机读取失败');
}

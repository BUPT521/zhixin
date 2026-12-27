import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/plan_service.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/plan_actions.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 待办的写入动作：新建、修改、删除、改状态与长按面板都走这里，写入之后由
/// 订阅带回界面；对话框与提示只对真实写入给出，取消与失败都不落库。
void main() {
  registerWorkspaceTests();

  late GlobalKey<NavigatorState> navigator;
  PlanItem? item;

  setUp(() {
    navigator = GlobalKey<NavigatorState>();
    item = null;
  });

  /// 应用根起来之后，测试再写前置数据并推一个动作宿主进去：宿主上的按钮各跑
  /// 一条动作，与首屏长按待办时的调用同一份。
  Future<void> pushHost(
    WidgetTester tester,
    Map<String, Future<void> Function(BuildContext)> actions,
  ) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => _ActionsHost(actions: actions)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openScope(WidgetTester tester) async {
    useFakeSecureStorage();
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(420, 1200),
    );
  }

  /// 推进界面与真实异步读写；不收起提示条，便于随后断言提示文字。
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

  /// 删除是软删除，按编号查询读不到这一行；这里直接看 `deleted_at` 写没写。
  Future<Map<String, Object?>?> readRow(WidgetTester tester, String id) async {
    final rows = await tester.runAsync(
      () => selectRows(
        scope!.testing.db,
        'plan_item',
        where: 'id = ?',
        whereArgs: [id],
      ),
    );
    return rows == null || rows.isEmpty ? null : rows.single;
  }

  Finder titleField() => find.descendant(
    of: find.widgetWithText(forui.FTextField, '待办名称'),
    matching: find.byType(EditableText),
  );

  testWidgets('新建时名称为空留在对话框，取消之后待办表里没有新行', (tester) async {
    await openScope(tester);
    await pushHost(tester, {
      '新增待办': (context) => TodoActions.add(context, suggestedTitle: '整理错题'),
    });

    await tester.tap(find.text('新增待办'));
    await tester.pumpAndSettle();
    expect(find.text('新建待办'), findsOneWidget, reason: '对话框标题');
    expect(
      tester.widget<EditableText>(titleField()).focusNode.hasFocus,
      isFalse,
      reason: '有预填标题时可以直接保存或选日期',
    );
    expect(
      tester.widget<EditableText>(titleField()).controller.text,
      '整理错题',
      reason: '从题目或标签进入时预填建议的标题',
    );

    await tester.enterText(titleField(), '   ');
    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(find.text('请填写待办名称。'), findsOneWidget);
    expect(find.text('新建待办'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await settlePlan(tester);
    final stored = await tester.runAsync(() => scope!.testing.tasks.items());
    expect(stored, isEmpty);

    await tester.tap(find.text('新增待办'));
    await tester.pumpAndSettle();
    expect(find.text('新建待办'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await settlePlan(tester);
    expect(await tester.runAsync(() => scope!.testing.tasks.items()), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新建待办选好开始日期与时刻，按 UTC 时刻落库并关联题目', (tester) async {
    await openScope(tester);
    final questionId = (await tester.runAsync(
      () => scope!.testing.questions.create(stem: '求条件概率'),
    ))!;
    await pushHost(tester, {
      '新增待办': (context) => TodoActions.add(
        context,
        questionId: questionId,
        suggestedTitle: '再练一次第 8 题',
      ),
    });

    await tester.tap(find.text('新增待办'));
    await tester.pumpAndSettle();

    // 先把日期选择关掉：没选日期时开始时间保持不变。
    final left = tester.getTopLeft(find.text('待办名称')).dx;
    expect(tester.getTopLeft(find.text('开始日期（可选）')).dx, left);
    await tester.showKeyboard(titleField());
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.widgetWithText(forui.FButton, '选择日期'));
    await tester.pumpAndSettle();
    expect(find.byType(forui.FCalendar), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(find.text('选择日期'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);

    await tester.showKeyboard(titleField());
    await tester.tap(find.widgetWithText(forui.FButton, '选择日期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    final today = DateTime.now();
    expect(find.text(formatDate(today)), findsOneWidget, reason: '回显选中的日期');
    expect(tester.testTextInput.isVisible, isFalse, reason: '选完日期可以直接选择时刻');
    expect(tester.getTopLeft(find.text('开始日期（可选）')).dx, left);
    expect(tester.getTopLeft(find.text('开始时刻（可选）')).dx, left);

    await tester.showKeyboard(titleField());
    await tester.tap(find.widgetWithText(forui.FButton, '全天'));
    await tester.pumpAndSettle();
    expect(find.text('选择开始时刻'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('09:00'), findsOneWidget, reason: '默认从 9 点起选');
    expect(tester.testTextInput.isVisible, isFalse, reason: '选完时刻可以直接保存');
    expect(tester.getTopLeft(find.text('开始时刻（可选）')).dx, left);

    await tester.tap(find.text('保存'));
    await settlePlan(tester);

    final stored = await tester.runAsync(() => scope!.testing.tasks.items());
    expect(stored, hasLength(1));
    final saved = stored!.single;
    expect(saved.title, '再练一次第 8 题');
    expect(saved.questionId, questionId);
    expect(saved.startAt!.isUtc, isTrue, reason: '选了时刻按 UTC 毫秒时刻存');
    expect(saved.startAt!.toLocal().hour, 9);
    expect(saved.startAt!.toLocal().minute, 0);
    expect(formatDate(saved.startAt!), formatDate(today));
    expect(find.text('已添加待办'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await settlePlan(tester);
    expect(await readItem(tester, saved.id), isNull);
    expect(
      await tester.runAsync(() => scope!.testing.questions.byId(questionId)),
      isNotNull,
    );
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('修改待办后立即返回，原页面卸载后仍能从提示条撤销', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '原待办名称'),
    ))!;
    final saved = (await readItem(tester, id))!;
    await pushHost(tester, {
      '编辑待办': (context) => TodoActions(context: context).edit(saved),
    });
    final page = tester.element(find.byType(_ActionsHost));
    await tester.tap(find.text('编辑待办'));
    await tester.pumpAndSettle();
    await tester.enterText(titleField(), '新的待办名称');
    await tester.tap(find.text('保存'));
    await waitFor(tester, find.text('已修改待办'));
    await tester.pumpAndSettle();
    expect((await readItem(tester, id))!.title, '新的待办名称');

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(page.mounted, isFalse);
    final undo = find
        .descendant(of: find.byType(forui.FToast), matching: find.text('撤销'))
        .hitTestable();
    expect(undo, findsOneWidget);
    await tester.tap(undo);
    await settlePlan(tester);
    expect((await readItem(tester, id))!.title, '原待办名称');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('修改同一字段先展示同步后的内容，保留输入，用户可以确认采用自己的内容', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '旧值'),
    ))!;
    final base = (await readItem(tester, id))!;
    await pushHost(tester, {
      '编辑待办': (context) => TodoActions(context: context).edit(base),
    });
    await tester.tap(find.text('编辑待办'));
    await tester.pumpAndSettle();
    await tester.enterText(titleField(), '我的新标题');
    final changedDate = DateTime.utc(2026, 12, 21, 9, 17, 46);
    await tester.runAsync(
      () => scope!.testing.tasks.updateItem(
        id,
        title: '另一台设备的标题',
        startAt: changedDate,
      ),
    );
    await tester.tap(find.text('保存'));
    await settlePlan(tester);
    expect(find.textContaining('另一台设备的标题'), findsOneWidget);
    expect(tester.widget<EditableText>(titleField()).controller.text, '我的新标题');
    expect((await readItem(tester, id))!.title, '另一台设备的标题');
    await tester.tap(find.text('继续保存'));
    await settlePlan(tester);
    final saved = (await readItem(tester, id))!;
    expect(saved.title, '我的新标题');
    expect(saved.startAt, changedDate);
    expect(find.text('已修改待办'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('修改待办名称保留关联题目和空开始时间，支持撤销', (tester) async {
    await openScope(tester);
    final questionId = (await tester.runAsync(
      () => scope!.testing.questions.create(stem: '求条件概率'),
    ))!;
    final id = (await tester.runAsync(
      () =>
          scope!.testing.tasks.createItem(title: '旧名称', questionId: questionId),
    ))!;
    final saved = await readItem(tester, id);
    await pushHost(tester, {
      '编辑待办': (context) => TodoActions(context: context).edit(saved!),
    });

    await tester.tap(find.text('编辑待办'));
    await tester.pumpAndSettle();
    expect(find.text('修改待办'), findsOneWidget);
    await tester.enterText(titleField(), '整理第三章');
    await tester.tap(find.text('保存'));
    await settlePlan(tester);

    final updated = await readItem(tester, id);
    expect(updated!.title, '整理第三章');
    expect(updated.startAt, isNull);
    expect(updated.questionId, questionId);
    expect(find.text('修改待办'), findsNothing);
    expect(find.text('已修改待办'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await settlePlan(tester);
    final restored = (await readItem(tester, id))!;
    expect(restored.title, '旧名称');
    expect(restored.questionId, questionId);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除确认说明题目与作答保留，取消之后待办还在', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '整理错题',
        startAt: DateTime(2026, 11, 12),
      ),
    ))!;
    final saved = await readItem(tester, id);
    item = saved;
    await pushHost(tester, {
      '删除待办': (context) => TodoActions(context: context).delete(item!),
    });

    await tester.tap(find.text('删除待办'));
    await tester.pumpAndSettle();
    expect(find.text('删除「整理错题」'), findsOneWidget);
    expect(find.text('只删除这条待办，关联的题目、作答和材料都会保留。'), findsOneWidget);

    await tester.tap(find.text('取消').last);
    await settlePlan(tester);
    final kept = await readItem(tester, id);
    expect(kept, isNotNull);
    expect(kept!.deletedAt, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('确认删除后提示条给出撤销，撤销把待办恢复', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '整理错题'),
    ))!;
    final saved = await readItem(tester, id);
    await pushHost(tester, {
      '删除待办': (context) => TodoActions(context: context).delete(saved!),
    });

    await tester.tap(find.text('删除待办'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await settlePlan(tester);
    expect(find.text('已删除待办'), findsOneWidget);
    expect((await readRow(tester, id))!['deleted_at'], isNotNull);
    expect(await readItem(tester, id), isNull, reason: '软删除之后首屏不再读出来');

    await tester.tap(find.text('撤销'));
    await settlePlan(tester);
    expect(find.textContaining('已撤销'), findsOneWidget);
    final restored = (await readItem(tester, id))!;
    expect(restored.deletedAt, isNull);
    expect(restored.title, '整理错题');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('勾选完成为已完成并给出撤销，撤销回到待办', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '整理错题'),
    ))!;
    final saved = await readItem(tester, id);
    await pushHost(tester, {
      '勾选完成': (context) => TodoActions(context: context).complete(saved!),
    });

    await tester.tap(find.text('勾选完成'));
    await settlePlan(tester);
    expect(find.text('已完成待办'), findsOneWidget);
    final done = await readItem(tester, id);
    expect(done!.status, PlanItemStatus.done);

    await tester.tap(find.text('撤销'));
    await settlePlan(tester);
    expect(find.textContaining('已撤销'), findsOneWidget);
    final reverted = await readItem(tester, id);
    expect(reverted!.status, PlanItemStatus.todo);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('重复勾选已完成的待办只读出跳过原因，恢复时提示已恢复为待办', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '整理错题'),
    ))!;
    await tester.runAsync(
      () => scope!.testing.tasks.setItemStatus(id, PlanItemStatus.done),
    );
    final saved = (await readItem(tester, id))!;
    await pushHost(tester, {
      '再勾一次': (context) => TodoActions(context: context).complete(saved),
      '恢复为待办': (context) =>
          TodoActions(context: context).setStatus(saved, PlanItemStatus.todo),
    });

    await tester.tap(find.text('再勾一次'));
    await settlePlan(tester);
    expect(find.text('待办已经是这个状态'), findsOneWidget);
    expect(find.text('撤销'), findsNothing, reason: '没有写入时不给撤销');
    final stillDone = await readItem(tester, id);
    expect(stillDone!.status, PlanItemStatus.done);

    await tester.tap(find.text('恢复为待办'));
    await settlePlan(tester);
    expect(find.text('已恢复为待办'), findsOneWidget);
    final reopened = await readItem(tester, id);
    expect(reopened!.status, PlanItemStatus.todo);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('长按面板按状态给出完成或恢复，改名与删除也在这里进来', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '整理错题',
        startAt: DateTime(2026, 11, 12, 9, 5).toUtc(),
      ),
    ))!;
    item = await readItem(tester, id);
    await pushHost(tester, {
      '打开面板': (context) => TodoActions(context: context).openSheet(item!),
    });

    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    expect(find.text('待办'), findsOneWidget, reason: '面板上的状态标签');
    expect(find.text('整理错题'), findsOneWidget);
    expect(find.text('开始于 11月12日 09:05'), findsOneWidget);
    expect(find.text('完成待办'), findsOneWidget);
    expect(find.text('恢复待办'), findsNothing);
    final delete = find.text('删除待办');
    expect(
      tester.widget<Text>(delete).style?.color,
      tester.element(delete).zhixin.colors.error,
    );

    await tester.tap(find.text('完成待办'));
    await settlePlan(tester);
    final done = await readItem(tester, id);
    expect(done!.status, PlanItemStatus.done);
    item = done;
    // 写入成功的提示条停在底部会挡住面板按钮，先让它自己收起。
    await clearToasts(tester);

    // 已完成的待办再打开面板，给出“恢复待办”。
    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('恢复待办'), findsOneWidget);
    expect(find.text('完成待办'), findsNothing);
    await tester.tap(find.text('恢复待办'));
    await settlePlan(tester);
    final reopened = await readItem(tester, id);
    expect(reopened!.status, PlanItemStatus.todo);
    await clearToasts(tester);

    // 面板上的编辑与删除各自打开对应的对话框，取消之后什么也不写。
    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑待办'));
    await tester.pumpAndSettle();
    expect(find.text('修改待办'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await settlePlan(tester);

    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除待办'));
    await tester.pumpAndSettle();
    expect(find.text('删除「整理错题」'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await settlePlan(tester);
    expect(await readItem(tester, id), isNotNull);
    expect((await readRow(tester, id))!['deleted_at'], isNull);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('写入失败时提示哪一步没完成，并说明原有的内容还在', (tester) async {
    await openScope(tester);
    final id = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '旧名称'),
    ))!;
    final saved = (await readItem(tester, id))!;
    final current = scope!.services;
    final failing = {'add', 'update', 'delete', 'status'};
    scope!.testing.replaceServices(
      AppServices(
        chat: current.chat,
        study: StudyServices(
          plan: _FailingPlan(current.study.plan, failing),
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
      '新建待办': (context) => TodoActions.add(context),
      '编辑待办': (context) => TodoActions(context: context).edit(saved),
      '删除待办': (context) => TodoActions(context: context).delete(saved),
      '勾选完成': (context) => TodoActions(context: context).complete(saved),
    });

    await tester.tap(find.text('新建待办'));
    await tester.pumpAndSettle();
    await tester.enterText(titleField(), '整理错题');
    await tester.tap(find.text('保存'));
    await settlePlan(tester);
    expect(find.text('保存待办没有完成。'), findsOneWidget);
    expect(tester.widget<EditableText>(titleField()).controller.text, '整理错题');
    await tester.tap(find.text('取消').last);
    await settlePlan(tester);

    await tester.tap(find.text('编辑待办'));
    await tester.pumpAndSettle();
    await tester.enterText(titleField(), '保留输入');
    await tester.tap(find.text('保存'));
    await settlePlan(tester);
    expect(find.text('修改待办没有完成。'), findsOneWidget);
    expect(tester.widget<EditableText>(titleField()).controller.text, '保留输入');
    failing.remove('update');
    await tester.tap(find.text('重试保存'));
    await settlePlan(tester);
    expect((await readItem(tester, id))!.title, '保留输入');
    await tester.tap(find.text('撤销'));
    await settlePlan(tester);
    await clearToasts(tester);

    await tester.tap(find.text('删除待办'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await settlePlan(tester);
    expect(find.text('删除待办没有完成。'), findsOneWidget);

    await tester.tap(find.text('勾选完成'));
    await settlePlan(tester);
    expect(find.text('修改待办状态没有完成。'), findsOneWidget);

    final kept = await tester.runAsync(() => scope!.testing.tasks.items());
    expect(kept, hasLength(1));
    expect(kept!.single.title, '旧名称');
    expect(kept.single.status, PlanItemStatus.todo);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}

/// 动作宿主：每个按钮跑一条待办动作，与首屏上长按或勾选时的调用同一份。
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

/// 待办写入失败时的替身：只让用例指定的方法抛错，其余照常走真实服务。
class _FailingPlan extends PlanService {
  _FailingPlan(PlanService inner, this.failing)
    : super(
        tasks: inner.tasks,
        runtime: inner.runtime,
        transactions: inner.transactions,
        receipts: inner.receipts,
      );

  final Set<String> failing;

  Never _fail() => throw StateError('本机写入失败');

  @override
  Future<WriteResult> addItem({
    String? questionId,
    required String title,
    DateTime? startAt,
  }) => failing.contains('add')
      ? _fail()
      : super.addItem(questionId: questionId, title: title, startAt: startAt);

  @override
  Future<WriteResult> updateItem({
    required String id,
    required String title,
    String? questionId,
    DateTime? startAt,
    PlanItem? initial,
  }) => failing.contains('update')
      ? _fail()
      : super.updateItem(
          id: id,
          initial: initial,
          title: title,
          questionId: questionId,
          startAt: startAt,
        );

  @override
  Future<WriteResult> deleteItem(String id) =>
      failing.contains('delete') ? _fail() : super.deleteItem(id);

  @override
  Future<WriteResult> setStatus(String id, PlanItemStatus status) =>
      failing.contains('status') ? _fail() : super.setStatus(id, status);
}

import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/plan_service.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/ui/shared/goal_picker.dart';
import 'package:zhixin/ui/features/tag_picker.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 文件导入明确区分直接导入、选标签导入与取消。多选标签页按常用、非常用与未使用
/// 分组，搜索与新建都在页面里，读不到标签时只提示、不打开页面。
void main() {
  registerWorkspaceTests();

  late GlobalKey<NavigatorState> navigator;
  List<Tag>? picked;

  setUp(() {
    navigator = GlobalKey<NavigatorState>();
    picked = null;
  });

  Widget hostButton(
    String label,
    Future<void> Function(BuildContext context) open,
  ) => pageHost(
    Builder(
      builder: (context) => Center(
        child: TextButton(
          onPressed: () => unawaited(open(context)),
          child: Text(label),
        ),
      ),
    ),
    scaffold: true,
  );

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

  test('归属选项只列仍然有效的标签，并把无归属排在最前', () {
    final options = goalChoiceOptionsFrom([
      (id: 'g1', title: '概率论期末', active: true),
      (id: 'g2', title: '已经删除的标签', active: false),
      (id: 'g3', title: '极限', active: true),
    ]);

    expect(options.keys.map((choice) => choice.goalId).toList(), [
      null,
      'g1',
      'g3',
    ]);
    expect(options[GoalChoice.unassigned], goalUnassigned);
    expect(options[GoalChoice('g1')], '概率论期末');
    expect(options.containsKey(GoalChoice('g2')), isFalse);
    expect(GoalChoice('g1'), const GoalChoice('g1'));
    expect(GoalChoice('g1').hashCode, const GoalChoice('g1').hashCode);
    expect(GoalChoice('g1'), isNot(GoalChoice.unassigned));
  });

  testWidgets('导入可以不加标签，点标签立即导入，取消不返回导入选择', (tester) async {
    GoalChoice? choice;
    await tester.pumpWidget(
      hostButton('选文件', (context) async {
        choice = await showFileImportSheet(
          context,
          title: '导入文本材料',
          fileName: '课堂讲义.txt',
          summary: '共 1 页',
          goals: [
            const Tag(id: 'g1', title: '概率论期末', targetDate: '2026-12-31'),
            const Tag(id: 'g2', title: '极限'),
            Tag(id: 'g3', title: '已删除', deletedAt: DateTime.utc(2026)),
          ],
        );
      }),
    );

    await tester.tap(find.text('选文件'));
    await tester.pumpAndSettle();
    expect(find.text(goalUnassigned), findsNothing);
    expect(find.text('不加标签导入'), findsOneWidget);
    expect(find.text('选择标签并导入'), findsOneWidget);
    expect(find.text('概率论期末'), findsOneWidget);
    expect(find.text('截止 2026-12-31'), findsOneWidget);
    expect(find.text('极限'), findsOneWidget);
    expect(find.text('导入'), findsNWidgets(2));
    expect(find.text('已删除'), findsNothing);

    await tester.tap(find.text('极限'));
    await tester.pumpAndSettle();
    expect(choice?.goalId, 'g2');

    await tester.tap(find.text('选文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('不加标签导入'));
    await tester.pumpAndSettle();
    expect(choice, GoalChoice.unassigned);

    await tester.tap(find.text('选文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(choice, isNull);
  });

  testWidgets('小屏大字下可读完长文件名与同步说明，标签失效时直接导入', (tester) async {
    tester.view.physicalSize = const Size(340, 410);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final name = '${'概率论课堂讲义第八章' * 6}课后习题与参考解法.pptx';
    GoalChoice? choice;
    await tester.pumpWidget(
      hostButton('选文件', (context) async {
        choice = await showFileImportSheet(
          context,
          title: '导入 PPT 演示文稿',
          fileName: name,
          summary: '共 4 页，逐页提取文字与备注。',
          goals: [Tag(id: 'g1', title: '归档', deletedAt: DateTime.utc(2026))],
        );
      }),
    );
    await tester.tap(find.text('选文件'));
    await tester.pumpAndSettle();
    expect(find.text(name), findsOneWidget);
    expect(find.text('取消').hitTestable(), findsOneWidget);
    expect(find.text('选择标签并导入'), findsNothing);
    await tester.scrollUntilVisible(find.textContaining('同步账号数据时一并上传'), 90);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('导入材料'), 90);
    await tester.pumpAndSettle();
    expect(find.text('取消').hitTestable(), findsOneWidget);
    await tester.tap(find.text('导入材料'));
    await tester.pumpAndSettle();
    expect(choice, GoalChoice.unassigned);
    expect(tester.takeException(), isNull);
  });

  testWidgets('标签目录为空时提示还没有标签', (tester) async {
    await tester.pumpWidget(
      hostButton('打开标签', (context) async {
        picked = await showTagPicker(
          context,
          tags: const [],
          selected: const [],
        );
      }),
    );

    await tester.tap(find.text('打开标签'));
    await tester.pumpAndSettle();
    expect(find.text('还没有标签'), findsOneWidget);
    expect(find.byKey(const ValueKey('tag-picker-save')), findsOneWidget);
  });

  testWidgets('搜索没有命中时写出搜索词，选项一条也不留', (tester) async {
    await tester.pumpWidget(
      hostButton('打开标签', (context) async {
        picked = await showTagPicker(
          context,
          tags: const [Tag(id: 'l1', title: '极限')],
          selected: const [],
        );
      }),
    );
    await tester.tap(find.text('打开标签'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('tag-picker-search')),
      '导数',
    );
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配的标签'), findsOneWidget);
    expect(find.byKey(const ValueKey('tag-picker-option-l1')), findsNothing);
  });

  testWidgets('多选标签页可以新建标签，保存时把它一起交出', (tester) async {
    await openScope(tester);
    await pushHost(tester, {
      '打开标签': (context) async {
        picked = await showTagPickerFor(context, selected: const []);
      },
    });

    await tester.tap(find.text('打开标签'));
    await settlePlan(tester);
    expect(find.byKey(const ValueKey('tag-picker-search')), findsNothing);
    expect(find.byKey(const ValueKey('tag-picker-create')), findsOneWidget);

    // 先取消一次新建：页面保持原样，选项没有多出来。
    await tester.tap(find.byKey(const ValueKey('tag-picker-create')));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(forui.FTextField, '标签名称'),
      findsOneWidget,
      reason: '新建走与标签页同一份对话框',
    );
    await tester.tap(find.text('取消').last);
    await settlePlan(tester);
    expect(find.byKey(const ValueKey('tag-picker-search')), findsNothing);
    expect(find.byKey(const ValueKey('tag-picker-create')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('tag-picker-create')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.widgetWithText(forui.FTextField, '标签名称'),
        matching: find.byType(EditableText),
      ),
      '极限',
    );
    await tester.tap(find.text('保存'));
    await settlePlan(tester);

    // 新建的标签立刻出现在页面里并处于选中状态。
    expect(find.text('极限'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settlePlan(tester);

    expect(picked?.map((tag) => tag.title).toList(), ['极限']);
    final stored = await tester.runAsync(() => scope!.study.plan.allTags());
    expect(stored!.map((tag) => tag.title).toList(), ['极限']);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('查不到标签时沿用搜索词，取消仍可继续查找，修改名称后连同原选择一起保存', (tester) async {
    await openScope(tester);
    final original = (await tester.runAsync(
      () => scope!.study.plan.createTag(title: '数学'),
    ))!;
    await pushHost(tester, {
      '打开标签': (context) async {
        picked = await showTagPickerFor(
          context,
          selected: [Tag(id: original.id, title: '数学')],
        );
      },
    });
    await tester.tap(find.text('打开标签'));
    await settlePlan(tester);
    final query = find.byKey(const ValueKey('tag-picker-search'));
    await tester.enterText(query, '  Taylor 展开  ');
    await tester.pumpAndSettle();
    final create = find.byKey(const ValueKey('tag-picker-create'));
    await tester.tap(create);
    await tester.pumpAndSettle();
    final title = find.descendant(
      of: find.widgetWithText(forui.FTextField, '标签名称'),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(title).controller.text, 'Taylor 展开');
    expect(find.text('修改标签'), findsNothing);
    await tester.tap(find.text('取消').last);
    await settlePlan(tester);
    expect(find.text('  Taylor 展开  '), findsOneWidget);
    expect(find.text('保存（已选 1 个）'), findsOneWidget);
    await tester.tap(create);
    await tester.pumpAndSettle();
    await tester.enterText(title, 'Taylor 展开式');
    await tester.tap(find.text('保存'));
    await settlePlan(tester);
    expect(find.text('Taylor 展开式'), findsOneWidget);
    expect(find.text('保存（已选 2 个）'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settlePlan(tester);
    expect(picked!.map((tag) => tag.title), ['数学', 'Taylor 展开式']);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('同名标签只选中一次，保留已存名称、常用状态与截止日期', (tester) async {
    await openScope(tester);
    await tester.runAsync(
      () => scope!.study.plan.addGoal(
        title: 'Taylor 展开',
        targetDate: '2028-06-18',
      ),
    );
    final original = (await tester.runAsync(() => scope!.study.plan.allTags()))!
        .single;
    await pushHost(tester, {
      '打开标签': (context) async {
        picked = await showTagPickerFor(context, selected: const []);
      },
    });
    await tester.tap(find.text('打开标签'));
    await settlePlan(tester);
    await tester.tap(find.byKey(const ValueKey('tag-picker-create')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.widgetWithText(forui.FTextField, '标签名称'),
        matching: find.byType(EditableText),
      ),
      'taylor   展开',
    );
    await tester.tap(find.text('保存'));
    await settlePlan(tester);
    expect(
      find.byKey(ValueKey('tag-picker-option-${original.id}')),
      findsOneWidget,
    );
    expect(find.text('保存（已选 1 个）'), findsOneWidget);
    await clearToasts(tester);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settlePlan(tester);
    expect(picked!.single.id, original.id);
    expect(picked!.single.title, original.title);
    expect(picked!.single.isPinned, isTrue);
    expect(picked!.single.targetDate, '2028-06-18');
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除未使用标签时撤销，恢复原来的勾选，不用重新打开页面', (tester) async {
    // 真实应用的提示会为底部保存操作留出位置，撤销后应能立即继续保存。
    await openApp(tester, size: const Size(390, 844));
    final created = (await tester.runAsync(
      () => scope!.study.plan.createTag(title: '旧标签'),
    ))!;
    final host = tester.state<NavigatorState>(find.byType(Navigator).first);
    final selected = showTagPickerFor(
      host.overlay!.context,
      selected: const [],
    );
    await waitFor(tester, find.byKey(const ValueKey('tag-picker-save')));
    await settlePlan(tester);
    expect(find.text('未使用标签'), findsOneWidget);
    expect(find.text('未被使用，可删除。'), findsNothing);

    final option = find.byKey(ValueKey('tag-picker-option-${created.id}'));
    await tester.tap(option);
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('tag-picker-delete-${created.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await settlePlan(tester);
    expect(option, findsOneWidget);
    expect(find.text('保存（已选 1 个）'), findsOneWidget);
    expect(
      find.descendant(of: option, matching: find.byIcon(FLucideIcons.check)),
      findsOneWidget,
    );

    await tester.tap(find.byKey(ValueKey('tag-picker-delete-${created.id}')));
    await tester.pumpAndSettle();
    expect(find.text('删除标签「旧标签」'), findsOneWidget);
    expect(find.text('未被任何内容使用，删除后可撤销。'), findsOneWidget);
    await tester.tap(find.text('删除').last);
    await settlePlan(tester);

    expect(
      find.byKey(ValueKey('tag-picker-option-${created.id}')),
      findsNothing,
    );
    expect(find.text('保存（已选 0 个）'), findsOneWidget);
    final remaining = await tester.runAsync(() => scope!.study.plan.allTags());
    expect(remaining, isEmpty);
    await tester.tap(find.widgetWithText(forui.FButton, '撤销'));
    await settlePlan(tester);
    expect(option, findsOneWidget);
    expect(find.text('保存（已选 1 个）'), findsOneWidget);
    final restored = await tester.runAsync(() => scope!.study.plan.allTags());
    expect(restored!.single.id, created.id);
    final save = find.byKey(const ValueKey('tag-picker-save'));
    expect(save.hitTestable(), findsOneWidget);
    await tester.tap(save);
    await settlePlan(tester);
    expect((await selected)?.single.id, created.id);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('确认删除前标签已关联到题目，保留标签和关联', (tester) async {
    await openScope(tester);
    final created = (await tester.runAsync(
      () => scope!.study.plan.createTag(title: '新用上的标签'),
    ))!;
    await pushHost(tester, {
      '打开标签': (context) async {
        picked = await showTagPickerFor(context, selected: const []);
      },
    });
    await tester.tap(find.text('打开标签'));
    await settlePlan(tester);
    await tester.tap(find.byKey(ValueKey('tag-picker-delete-${created.id}')));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => scope!.chat.learning.capture(
        stem: '在别处关联',
        tagNames: const ['新用上的标签'],
      ),
    );
    expect(
      await tester.runAsync(() => scope!.study.plan.unusedTagIds()),
      isEmpty,
    );
    await tester.tap(find.text('删除').last);
    await settlePlan(tester);
    final remaining = await tester.runAsync(() => scope!.study.plan.allTags());
    expect(remaining!.single.id, created.id);
    expect(
      await tester.runAsync(() => scope!.study.plan.unusedTagIds()),
      isEmpty,
    );
    expect(find.textContaining('标签已在使用'), findsOneWidget);
    expect(
      find.byKey(ValueKey('tag-picker-option-${created.id}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('tag-picker-delete-${created.id}')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('读取标签列表失败时只提示，不打开页面', (tester) async {
    await openScope(tester);
    _replacePlan(scope!, _FailingPlan(scope!.study.plan, {'allTags'}));
    await pushHost(tester, {
      '打开标签': (context) async {
        picked = await showTagPickerFor(context, selected: const []);
      },
    });

    await tester.tap(find.text('打开标签'));
    await settlePlan(tester);
    expect(
      find.textContaining('读取标签列表没有完成'),
      findsOneWidget,
      reason: '读不到标签时给出可以再试一次的说明',
    );
    expect(find.byKey(const ValueKey('tag-picker-save')), findsNothing);
    expect(picked, isNull);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('新建与删除标签失败时提示哪一步没完成，已有标签不动', (tester) async {
    await openScope(tester);
    final created = (await tester.runAsync(
      () => scope!.study.plan.createTag(title: '旧标签'),
    ))!;
    _replacePlan(
      scope!,
      _FailingPlan(scope!.study.plan, {'createTag', 'deleteGoal'}),
    );
    await pushHost(tester, {
      '打开标签': (context) async {
        picked = await showTagPickerFor(context, selected: const []);
      },
    });

    await tester.tap(find.text('打开标签'));
    await settlePlan(tester);
    await tester.tap(find.byKey(const ValueKey('tag-picker-create')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.widgetWithText(forui.FTextField, '标签名称'),
        matching: find.byType(EditableText),
      ),
      '新标签',
    );
    await tester.tap(find.text('保存'));
    await settlePlan(tester);
    expect(find.textContaining('新建标签没有完成'), findsOneWidget);

    final option = find.byKey(ValueKey('tag-picker-option-${created.id}'));
    await tester.tap(option);
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('tag-picker-delete-${created.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await settlePlan(tester);
    expect(find.textContaining('删除标签没有完成'), findsOneWidget);
    await clearToasts(tester);
    expect(option, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await settlePlan(tester);
    expect(picked?.single.id, created.id);

    final remaining = await tester.runAsync(() => scope!.study.plan.allTags());
    expect(remaining!.map((tag) => tag.title).toList(), ['旧标签']);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}

/// 把待办服务换成一个只让指定方法失败的替身，其余服务照旧。
void _replacePlan(AppScopeState scope, PlanService plan) {
  final current = scope.services;
  scope.testing.replaceServices(
    AppServices(
      chat: current.chat,
      study: StudyServices(
        plan: plan,
        continueLast: current.study.continueLast,
      ),
      library: current.library,
      memory: current.memory,
      settings: current.settings,
      data: current.data,
      account: current.account,
    ),
  );
}

/// 动作宿主：每个按钮跑一条标签面板的打开动作。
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

/// 标签读取与写入失败时的替身：只让用例指定的方法抛错，其余照常走真实服务。
class _FailingPlan extends PlanService {
  _FailingPlan(PlanService inner, this.failing)
    : super(
        tasks: inner.tasks,
        runtime: inner.runtime,
        transactions: inner.transactions,
        receipts: inner.receipts,
      );

  final Set<String> failing;

  Never _fail() => throw StateError('本机读取失败');

  @override
  Future<List<Tag>> allTags() =>
      failing.contains('allTags') ? _fail() : super.allTags();

  @override
  Future<Set<String>> unusedTagIds() =>
      failing.contains('unusedTagIds') ? _fail() : super.unusedTagIds();

  @override
  Future<({String id, WriteResult result})> createTag({
    required String title,
    String? targetDate,
    bool pinned = false,
  }) => failing.contains('createTag')
      ? _fail()
      : super.createTag(title: title, targetDate: targetDate, pinned: pinned);

  @override
  Future<WriteResult> deleteGoal(String id, {bool onlyIfUnused = false}) =>
      failing.contains('deleteGoal')
      ? _fail()
      : super.deleteGoal(id, onlyIfUnused: onlyIfUnused);
}

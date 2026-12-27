import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/paged_result.dart';
import 'package:zhixin/application/search_service.dart';
import 'package:zhixin/domain/models/material.dart' as domain;
import 'package:zhixin/ui/design/zhixin_sheet_options.dart';
import 'package:zhixin/ui/features/home_shell.dart';
import 'package:zhixin/ui/features/material_picker.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 材料选择器：按标题、来源与页标签过滤候选，没有命中时给空态与清除，
/// 选中之后的返回值与原来一致。
void main() {
  registerWorkspaceTests();

  Finder pickerTitle(String title) => find.descendant(
    of: find.byType(MaterialPicker),
    matching: find.text(title),
  );

  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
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

  Future<void> pumpUntilGone(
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
      if (finder.evaluate().isEmpty) return;
    }
    fail('等待界面移除超时：$finder');
  }

  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
  }

  testWidgets('材料选择器按标题与页标签过滤，没有命中时给空态与清除', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settle(tester);

    final probability = await tester.runAsync(() async {
      final id = await scope!.testing.materials.create(title: '概率论讲义');
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 1,
        content: '条件概率的定义与乘法公式。',
      );
      return id;
    });
    await tester.runAsync(() async {
      final id = await scope!.testing.materials.create(title: '线性代数讲义');
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 2,
        content: '矩阵的秩按行阶梯形里的非零行计数。',
        label: '秩与行阶梯',
      );
    });

    // 选择器从讨论页打开；这里直接从应用内的上下文调起，验证同一条返回路径。
    final context = tester.element(find.byType(HomeShell));
    MaterialSelection? selection;
    await tester.runAsync(() async {
      unawaited(
        showMaterialPicker(
          context,
          initialMaterialId: 'other-material',
          initialPageNo: 1,
        ).then((value) => selection = value),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    await pumpUntil(tester, find.text('查找材料'));
    expect(pickerTitle('概率论讲义'), findsOneWidget);
    expect(pickerTitle('线性代数讲义'), findsOneWidget);
    // 两个候选共享一组分片卡片。
    final slices = tester.widgetList<GroupCardSlice>(
      find.descendant(
        of: find.byType(MaterialPicker),
        matching: find.byType(GroupCardSlice),
      ),
    );
    expect(slices.map((slice) => slice.index), [0, 1]);
    expect(slices.map((slice) => slice.count), everyElement(2));
    expect(
      find.descendant(
        of: find.byType(MaterialPicker),
        matching: find.widgetWithText(GroupRow, '概率论讲义'),
      ),
      findsOneWidget,
    );

    final pickerField = find.descendant(
      of: find.byKey(const ValueKey('material-picker-search')),
      matching: find.byType(EditableText),
    );

    // 标题过滤：另一份材料从候选里消失。
    await tester.enterText(pickerField, '概率');
    await tester.pump(const Duration(milliseconds: 300));
    await pumpUntil(tester, find.text('标题命中'));
    await pumpUntilGone(tester, pickerTitle('线性代数讲义'));
    expect(pickerTitle('概率论讲义'), findsOneWidget);

    // 页标签过滤：命中原因写明第几页的标签。
    await tester.enterText(pickerField, '秩与行阶梯');
    await tester.pump(const Duration(milliseconds: 300));
    await pumpUntil(tester, find.text('第 2 页的标签命中'));
    await pumpUntilGone(tester, pickerTitle('概率论讲义'));
    expect(pickerTitle('线性代数讲义'), findsOneWidget);

    // 没有命中时保留查询，并给出清除；清除之后回到全部候选。
    await tester.enterText(pickerField, '不存在的材料');
    await tester.pump(const Duration(milliseconds: 300));
    await pumpUntil(tester, find.text('没有找到匹配的材料'));
    expect(find.text('清除查询'), findsOneWidget);
    await tester.tap(find.text('清除查询'));
    await pumpUntil(tester, pickerTitle('概率论讲义'));
    expect(pickerTitle('线性代数讲义'), findsOneWidget);
    expect(find.text('没有找到匹配的材料'), findsNothing);
    expect(tester.widget<EditableText>(pickerField).controller.text, isEmpty);

    // 选中材料之后仍走原来的页码选择，返回值不变。
    await tester.tap(pickerTitle('概率论讲义'));
    await pumpUntil(tester, find.text('《概率论讲义》的哪一页'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('第 1 页'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(GroupRow, '第 1 页'), findsOneWidget);
    expect(
      tester
          .widget<ZhixinSheetOption>(
            find.widgetWithText(ZhixinSheetOption, '第 1 页'),
          )
          .selected,
      isFalse,
      reason: '其他材料的同一页码不能标成已选',
    );
    await tester.tap(find.text('第 1 页'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    expect(selection, isNotNull);
    expect(selection!.materialId, probability);
    expect(selection!.pageNo, 1);
    expect(selection!.label, '《概率论讲义》第 1 页');
    expect(tester.takeException(), isNull);
  });

  testWidgets('页码面板优先展示命中原句，返回保留查找，原文改动后可另选一页', (tester) async {
    await openApp(tester, size: const Size(390, 844));
    final material = scope!.library.material;
    final id = (await tester.runAsync(() async {
      final id = await material.create(title: '积分讲义');
      await material.addPage(materialId: id, pageNo: 1, content: '第一章。');
      await material.addPage(materialId: id, pageNo: 2, content: '第二章。');
      await material.addPage(
        materialId: id,
        pageNo: 86,
        content: '${'先介绍基本性质。' * 12}最后给出换元公式。',
      );
      return id;
    }))!;
    final result = showMaterialPicker(
      tester.element(find.byType(HomeShell)),
      initialMaterialId: id,
      initialPageNo: 1,
      selectionHint: '选中的页面会添加到题目出处。',
    );
    final field = find.descendant(
      of: find.byType(MaterialPicker),
      matching: find.byType(EditableText),
    );
    await pumpUntil(tester, field);
    await tester.pumpAndSettle();
    await tester.enterText(field, '换元公式');
    await pumpUntil(tester, find.text('第 86 页的正文命中'));

    Future<void> openPages() async {
      await tester.tap(pickerTitle('积分讲义'));
      await pumpUntil(tester, find.text('《积分讲义》的哪一页'));
      await tester.pumpAndSettle();
      expect(find.text('选中的页面会添加到题目出处。'), findsOneWidget);
    }

    await openPages();
    final rows = find.byType(ZhixinSheetOption);
    expect(tester.widgetList<ZhixinSheetOption>(rows).map((row) => row.title), [
      '第 86 页',
      '第 1 页',
      '第 2 页',
    ]);
    expect(
      tester.widget<ZhixinSheetOption>(rows.first).subtitle,
      contains('换元公式'),
    );
    expect(tester.widget<ZhixinSheetOption>(rows.first).selected, isFalse);
    expect(tester.widget<ZhixinSheetOption>(rows.at(1)).selected, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(field).controller.text, '换元公式');
    expect(find.text('第 86 页的正文命中'), findsOneWidget);

    // 正文已修改时，重新打开只展示当前页文，不再把旧摘录当作命中。
    await tester.runAsync(() async {
      final page = await material.page(id, 86);
      await material.correctPage(page: page!, corrected: '这一页只保留定义。');
    });
    await openPages();
    expect(tester.widget<ZhixinSheetOption>(rows.first).title, '第 1 页');
    expect(find.text('这一页只保留定义。'), findsOneWidget);
    expect(find.textContaining('换元公式'), findsNothing);
    await tester.tap(find.text('第 2 页'));
    await tester.pumpAndSettle();
    expect(find.byType(MaterialPicker), findsNothing);
    final selected = await result;
    expect(selected!.materialId, id);
    expect(selected.pageNo, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('按标题或标签筛选笔记，同名可先查看正文，返回后仍能选择目标', (tester) async {
    await openApp(tester, size: const Size(390, 844));
    final service = scope!.library.material;
    final id = (await tester.runAsync(() async {
      final tag = await scope!.testing.tasks.createGoal(title: '线性代数');
      final note = await service.writeNote(
        title: '期末小结',
        content: '矩阵的秩和基。',
        goalId: tag,
      );
      await service.addPage(
        materialId: note.materialId,
        pageNo: 2,
        content: '复习例题。',
      );
      await service.writeNote(title: '期末小结', content: '概率的定义。');
      await service.writeNote(title: 'SQL 语法', content: '查询语句。');
      await service.create(title: '普通材料');
      return note.materialId;
    }))!;
    final result = showNotePicker(tester.element(find.byType(HomeShell)));
    final field = find.descendant(
      of: find.byKey(const ValueKey('note-picker-search')),
      matching: find.byType(EditableText),
    );
    await pumpUntil(tester, field);
    await tester.pumpAndSettle();
    expect(find.text('期末小结'), findsNWidgets(2));
    expect(find.text('查看'), findsNWidgets(2));
    expect(find.text('普通材料'), findsNothing);
    await tester.enterText(field, 'sql');
    await tester.pumpAndSettle();
    expect(find.text('SQL 语法'), findsOneWidget);
    expect(find.text('期末小结'), findsNothing);
    await tester.enterText(field, '不存在的笔记');
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配的笔记'), findsOneWidget);
    await tester.tap(find.text('清除查询'));
    await tester.pumpAndSettle();
    expect(find.text('期末小结'), findsNWidgets(2));

    await tester.enterText(field, '线性代数');
    await tester.pumpAndSettle();
    expect(find.text('期末小结'), findsOneWidget);
    expect(find.textContaining('追加到第 1 页'), findsOneWidget);
    await tester.tap(find.text('查看'));
    await pumpUntil(tester, find.text('矩阵的秩和基。'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(field).controller.text, '线性代数');
    await tester.tap(find.text('期末小结'));
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect((await result)!.id, id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('材料查找失败之后只留说明，不再挂着“正在查找…”', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settle(tester);

    await tester.runAsync(() async {
      final id = await scope!.testing.materials.create(title: '概率论讲义');
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 1,
        content: '条件概率的定义与乘法公式。',
      );
    });

    final context = tester.element(find.byType(HomeShell));
    await tester.runAsync(() async {
      unawaited(showMaterialPicker(context));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    await pumpUntil(tester, find.text('查找材料'));

    final pickerField = find.descendant(
      of: find.byKey(const ValueKey('material-picker-search')),
      matching: find.byType(EditableText),
    );
    final search = scope!.library.search;
    _replaceLibrary(search: _FailingSearchService(search));
    await tester.enterText(pickerField, '概率');
    await tester.pump(const Duration(milliseconds: 300));
    await pumpUntil(tester, find.textContaining('查找材料没有完成'));
    expect(find.text('查找材料没有完成，请重试。'), findsOneWidget);
    expect(find.text('正在查找…'), findsNothing);
    _replaceLibrary(search: search);
    await tester.tap(find.text('重试'));
    await pumpUntil(tester, pickerTitle('概率论讲义'));
    expect(tester.widget<EditableText>(pickerField).controller.text, '概率');
    expect(find.textContaining('查找材料没有完成'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长材料列表按需构建，滚动后搜索仍从首项显示并可翻页', (tester) async {
    await openApp(tester, size: const Size(390, 844));
    await tester.runAsync(() async {
      for (var i = 0; i < 45; i++) {
        await scope!.testing.materials.create(title: '讲义第$i册');
      }
    });
    final context = tester.element(find.byType(HomeShell));
    unawaited(showMaterialPicker(context));
    await pumpUntil(tester, find.byType(MaterialPicker));
    await tester.pumpAndSettle();
    final rows = find.descendant(
      of: find.byType(MaterialPicker),
      matching: find.byType(GroupCardSlice, skipOffstage: false),
    );
    expect(rows.evaluate().length, inExclusiveRange(0, 45));
    final list = find.descendant(
      of: find.byType(MaterialPicker),
      matching: find.byType(ListView),
    );
    await tester.drag(list, const Offset(0, -360));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(MaterialPicker),
        matching: find.byType(EditableText),
      ),
      '讲义',
    );
    await pumpUntil(tester, find.text('标题命中'));
    await tester.pumpAndSettle();
    expect(tester.widget<GroupCardSlice>(rows.first).index, 0);
    expect(tester.widget<GroupCardSlice>(rows.first).count, kSearchPageSize);
    for (var i = 0; i < 12; i++) {
      await tester.drag(list, const Offset(0, -330));
      await settle(tester);
      if (tester.widget<GroupCardSlice>(rows.first).count > kSearchPageSize) {
        break;
      }
    }
    expect(
      tester.widget<GroupCardSlice>(rows.first).count,
      greaterThan(kSearchPageSize),
    );
  });

  testWidgets('读取页码失败后可从原列表重新选择同一份材料', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settle(tester);

    await tester.runAsync(() async {
      final id = await scope!.testing.materials.create(title: '概率论讲义');
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 1,
        content: '条件概率的定义与乘法公式。',
      );
    });

    final context = tester.element(find.byType(HomeShell));
    MaterialSelection? selection;
    await tester.runAsync(() async {
      unawaited(showMaterialPicker(context).then((value) => selection = value));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    await pumpUntil(tester, find.text('查找材料'));
    expect(pickerTitle('概率论讲义'), findsOneWidget);

    // 选好材料之后再读页码：注入一次失败，提示要出现，异常不留给框架。
    final original = scope!.library.material;
    _replaceLibrary(material: _FailingMaterialService(original));
    await tester.tap(pickerTitle('概率论讲义'));
    await pumpUntil(tester, find.textContaining('读取这份材料的页码没有完成'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    expect(selection, isNull);
    expect(pickerTitle('概率论讲义'), findsOneWidget);
    _replaceLibrary(material: original);
    await tester.tap(pickerTitle('概率论讲义'));
    await pumpUntil(tester, find.text('《概率论讲义》的哪一页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 1 页'));
    await settle(tester);
    expect(selection?.pageNo, 1);
    expect(tester.takeException(), isNull);
  });
}

/// 只替换页面经 AppScope 取到的材料与查找服务，其余服务保持原样。
void _replaceLibrary({MaterialService? material, SearchService? search}) {
  final current = scope!.services;
  final library = current.library;
  scope!.testing.replaceServices(
    AppServices(
      chat: current.chat,
      study: current.study,
      library: LibraryServices(
        material: material ?? library.material,
        search: search ?? library.search,
        searchIndexFactory: library.searchIndexFactory,
      ),
      memory: current.memory,
      settings: current.settings,
      data: current.data,
      account: current.account,
    ),
  );
}

/// 材料查找服务替身：查找接口抛出失败，其余访问照常转发。
class _FailingSearchService extends SearchService {
  _FailingSearchService(SearchService inner)
    : super(evidence: inner.evidence, materials: inner.materials);

  @override
  Future<PagedResult<MaterialMatch>> searchMaterialsPage(
    String query, {
    int offset = 0,
    int pageSize = kSearchPageSize,
  }) async => throw StateError('测试注入：材料查找失败');
}

/// 材料服务替身：读取页码抛出失败，其余访问照常转发。
class _FailingMaterialService extends MaterialService {
  _FailingMaterialService(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  @override
  Future<List<domain.MaterialPage>> pages(String materialId) async =>
      throw StateError('测试注入：材料页码读取失败');
}

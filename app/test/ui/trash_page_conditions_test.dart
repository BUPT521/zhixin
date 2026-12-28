import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/trash_service.dart';
import 'package:zhixin/ui/design/zhixin_chip.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/ui/features/trash_page.dart';
import 'package:zhixin/ui/shared/format.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart' show ListSkeleton;

import 'workspace_support.dart';

/// 回收站的筛选、保留期说明与还原条件：只列本机还有正文的删除，按类型筛，
/// 到期写“已到期”，缺少附件时说明并禁用还原，记录在还原前变化时给出刷新提示。
void main() {
  registerWorkspaceTests();

  /// 提示只挂几秒；`settle` 结尾会把它推进到收起，所以看提示时只推进几帧。
  Future<void> pumpBrief(WidgetTester tester) async {
    for (var round = 0; round < 10; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  }

  Finder inCard(String title, String label) => find.descendant(
    of: find.ancestor(of: find.text(title), matching: find.byType(forui.FCard)),
    matching: find.widgetWithText(forui.FButton, label),
  );

  void replaceTrash(TrashService trash) {
    final current = scope!.services;
    final data = current.data;
    scope!.testing.replaceServices(
      AppServices(
        chat: current.chat,
        study: current.study,
        library: current.library,
        memory: current.memory,
        settings: current.settings,
        data: DataServices(
          packages: data.packages,
          receipts: data.receipts,
          undo: data.undo,
          restorePackage: data.restorePackage,
          trash: trash,
        ),
        account: current.account,
      ),
    );
  }

  testWidgets('首读失败只显示重试，重试读到空列表才显示回收站为空', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final trash = _RetryTrash();
    replaceTrash(trash);
    await openMineEntry(tester, '回收站');
    expect(trash.calls, 1);
    expect(find.textContaining('读取回收站没有完成'), findsOneWidget);
    expect(find.byType(ListSkeleton), findsNothing);
    expect(find.text('回收站是空的'), findsNothing);
    await tester.tap(find.text('重试'));
    await settle(tester);
    expect(trash.calls, 2);
    expect(find.text('回收站是空的'), findsOneWidget);
    expect(find.textContaining('保留 14 天'), findsOneWidget);
    expect(find.byType(ZhixinChip), findsNothing);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('还原成功后刷新失败不再列出已还原的记录，重试后才能清理其他记录', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    replaceTrash(_RefreshFailureTrash());
    await openMineEntry(tester, '回收站');
    await tester.tap(inCard('待还原', '还原'));
    await settle(tester);
    expect(find.text('待还原'), findsNothing);
    expect(find.textContaining('读取回收站没有完成'), findsOneWidget);
    final purge = inCard('另一条待办', '提前清理');
    expect(tester.widget<forui.FButton>(purge).onPress, isNull);

    await tester.tap(find.text('重试'));
    await settle(tester);
    expect(tester.widget<forui.FButton>(purge).onPress, isNotNull);
    await tester.tap(purge);
    await settle(tester);
    await tester.tap(find.text('继续'));
    await settle(tester);
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(tester.widget<forui.FButton>(purge).onPress, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('回收站按类型筛选，没有结果时能直接清除筛选', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      final material = await scope!.library.material.create(title: '待删讲义');
      await scope!.testing.tasks.createItem(title: '待删待办');
      await scope!.library.material.delete(material);
      final items = await scope!.testing.tasks.items();
      await scope!.testing.tasks.deleteItem(items.single.id);
    });

    await openMineEntry(tester, '回收站');
    expect(find.byType(TrashPage), findsOneWidget);
    expect(find.text('待删讲义'), findsOneWidget);
    expect(find.text('待删待办'), findsOneWidget);

    // 按“材料”筛：待办那一行不出现。
    await tester.tap(find.widgetWithText(ZhixinChip, '材料'));
    await settle(tester);
    expect(find.text('待删讲义'), findsOneWidget);
    expect(find.text('待删待办'), findsNothing);

    // 筛“记忆”时一条都没有，直接提供清除筛选操作。
    await tester.tap(find.widgetWithText(ZhixinChip, '记忆'));
    await settle(tester);
    expect(find.text('没有这一类内容'), findsOneWidget);
    expect(find.text('清除筛选'), findsOneWidget);
    expect(find.text('待删讲义'), findsNothing);

    // 回到“全部”时两条都在。
    await tester.tap(find.text('清除筛选'));
    await settle(tester);
    expect(find.text('待删讲义'), findsOneWidget);
    expect(find.text('待删待办'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('过了保留期的条目写已到期，没过期的写保留到哪一天', (tester) async {
    final now = DateTime(2026, 12, 22, 10);
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    late String expiredId;
    late String keptId;
    await tester.runAsync(() async {
      final expired = await scope!.testing.tasks.createItem(title: '早该过期的待办');
      final kept = await scope!.testing.tasks.createItem(title: '还在保留期的待办');
      expiredId = expired;
      keptId = kept;
      await scope!.testing.tasks.deleteItem(expiredId);
      await scope!.testing.tasks.deleteItem(keptId);
      // 直接改删除时间：界面按这条时间算十四天保留期。
      await updateRow(
        scope!.testing.db,
        'plan_item',
        {'deleted_at': formatDateTime(now.subtract(const Duration(days: 20)))},
        where: 'id = ?',
        whereArgs: [expiredId],
      );
    });

    await openMineEntry(tester, '回收站');
    expect(find.textContaining('已到期'), findsOneWidget);
    expect(
      find.textContaining('保留至 ${dateText(now.add(const Duration(days: 14)))}'),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('回收站内容较多时按标题与类型一起查找，移动光标和清空都不用重读', (tester) async {
    await openApp(tester, size: const Size(320, 820));
    final trash = _ManyEntries();
    replaceTrash(trash);
    await openMineEntry(tester, '回收站');
    final search = find.descendant(
      of: find.byKey(const ValueKey('trash-query')),
      matching: find.byType(EditableText),
    );
    expect(search, findsOneWidget);
    await tester.enterText(search, '  xUnit ');
    await settle(tester);
    expect(find.text('Xunit 讨论'), findsOneWidget);
    expect(find.text('xUnit 讲义'), findsOneWidget);
    expect(find.text('普通题目 0'), findsNothing);
    await preview(tester, 'trash-filter');
    final input = tester.widget<EditableText>(search).controller;
    input.selection = const TextSelection.collapsed(offset: 3);
    await tester.tap(find.widgetWithText(ZhixinChip, '材料'));
    await settle(tester);
    expect(input.selection.baseOffset, 3);
    expect(find.text('Xunit 讨论'), findsNothing);
    expect(find.text('xUnit 讲义'), findsOneWidget);
    await tester.enterText(search, '不存在');
    await settle(tester);
    expect(find.text('没有匹配的标题'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('trash-query-clear')));
    await settle(tester);
    expect(input.text, isEmpty);
    expect(find.text('xUnit 讲义'), findsOneWidget);
    expect(find.text('Xunit 讨论'), findsNothing);
    await tester.tap(find.widgetWithText(ZhixinChip, '全部'));
    await settle(tester);
    expect(find.text('普通题目 0'), findsOneWidget);
    expect(trash.reads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('缺少附件的条目说明缺几个并禁用还原', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      final id = await scope!.library.material.create(title: '带附件的讲义');
      // 记一个本机没有对应文件的内容散列：还原之前读不到它就是缺附件。
      await updateRow(
        scope!.testing.db,
        'material',
        {'source_file_hash': 'a' * 64},
        where: 'id = ?',
        whereArgs: [id],
      );
      await scope!.library.material.delete(id);
    });

    await openMineEntry(tester, '回收站');
    expect(find.text('带附件的讲义'), findsOneWidget);
    expect(find.textContaining('缺少 1 个附件，需先从备份恢复'), findsOneWidget);
    final restore = tester.widget<forui.FButton>(inCard('带附件的讲义', '还原'));
    expect(restore.onPress, isNull, reason: '附件不全时不能还原');
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('还原时记录已经变化，说明这条仍在回收站并可以再试', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String itemId;
    await tester.runAsync(() async {
      itemId = await scope!.testing.tasks.createItem(title: '会被改掉的待办');
      await scope!.testing.tasks.deleteItem(itemId);
    });
    await openMineEntry(tester, '回收站');
    expect(find.text('会被改掉的待办'), findsOneWidget);

    // 页面读过之后把删除时间改掉：还原时按旧时间核对就对不上了。
    await tester.runAsync(
      () => updateRow(
        scope!.testing.db,
        'plan_item',
        {
          'deleted_at': formatDateTime(
            DateTime.now().subtract(const Duration(minutes: 1)),
          ),
        },
        where: 'id = ?',
        whereArgs: [itemId],
      ),
    );
    await tester.tap(inCard('会被改掉的待办', '还原'));
    await pumpBrief(tester);

    expect(find.textContaining('这条记录已变化，请刷新回收站'), findsOneWidget);
    expect(find.textContaining('请重试'), findsOneWidget);
    final left = await tester.runAsync(() => scope!.data.trash.entries());
    expect(
      left!.map((entry) => entry.id),
      contains(itemId),
      reason: '还原没有生效，记录还在回收站里',
    );
    await settle(tester);
    expect(tester.takeException(), isNull);
  });
}

class _ManyEntries extends Fake implements TrashService {
  int reads = 0;

  @override
  Future<List<TrashEntry>> entries() async {
    reads++;
    TrashEntry item(TrashKind kind, String title) => TrashEntry(
      kind: kind,
      id: title,
      title: title,
      detail: kind.label,
      deletedAt: DateTime(2026, 12, 22, 10, 35),
      missingAttachments: const [],
    );
    return [
      for (var i = 0; i < 250; i++) item(TrashKind.question, '普通题目 $i'),
      item(TrashKind.conversation, 'Xunit 讨论'),
      item(TrashKind.material, 'xUnit 讲义'),
    ];
  }
}

class _RetryTrash extends Fake implements TrashService {
  int calls = 0;

  @override
  Future<List<TrashEntry>> entries() async {
    if (++calls == 1) throw StateError('读取回收站失败');
    return const [];
  }
}

class _RefreshFailureTrash extends Fake implements TrashService {
  final items = [
    for (final title in ['待还原', '另一条待办'])
      TrashEntry(
        kind: TrashKind.planItem,
        id: title,
        title: title,
        detail: '待办',
        deletedAt: DateTime(2026, 12, 22),
        missingAttachments: const [],
      ),
  ];
  int reads = 0;

  @override
  Future<List<TrashEntry>> entries() async {
    if (++reads == 2) throw StateError('还原后刷新失败');
    return List.unmodifiable(items);
  }

  @override
  Future<void> restore(TrashEntry entry) async {
    items.remove(entry);
  }
}

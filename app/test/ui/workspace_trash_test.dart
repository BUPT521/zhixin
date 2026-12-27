import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/features/trash_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
    for (var round = 0; round < 240; round++) {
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

  testWidgets('回收站还原删除的目标，待办清理需要两次确认', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String goalId;
    late String itemId;
    await tester.runAsync(() async {
      goalId = await scope!.testing.tasks.createGoal(title: '期末复习');
      itemId = await scope!.testing.tasks.createItem(title: '整理错题');
      await scope!.testing.tasks.deleteGoal(goalId);
      await scope!.testing.tasks.deleteItem(itemId);
    });

    await openMineEntry(tester, '回收站');
    final trashList = find
        .descendant(of: find.byType(TrashPage), matching: find.byType(ListView))
        .first;
    final trashHeader = find
        .descendant(
          of: find.byType(TrashPage),
          matching: find.byType(ZhixinHeader),
        )
        .first;
    final inset = tester
        .widget<ListView>(trashList)
        .padding!
        .resolve(TextDirection.ltr)
        .top;
    expect(
      tester.getTopLeft(trashList).dy + inset,
      greaterThanOrEqualTo(tester.getBottomLeft(trashHeader).dy),
    );
    expect(find.text('回收站'), findsOneWidget);
    expect(find.text('期末复习'), findsOneWidget);
    expect(find.text('整理错题'), findsOneWidget);

    Finder cardOf(String title) =>
        find.ancestor(of: find.text(title), matching: find.byType(forui.FCard));
    Finder inCard(String title, String label) => find.descendant(
      of: cardOf(title),
      matching: find.widgetWithText(forui.FButton, label),
    );

    await tester.tap(inCard('期末复习', '还原'));
    await settle(tester);
    expect(
      await tester.runAsync(() => scope!.testing.tasks.goalById(goalId)),
      isNotNull,
      reason: '还原之后目标回到安排视图',
    );
    expect(find.text('期末复习'), findsNothing);

    await tester.tap(inCard('整理错题', '提前清理'));
    await settle(tester);
    expect(find.text('提前清理「整理错题」'), findsOneWidget);
    await tester.tap(find.text('继续'));
    await settle(tester);
    expect(find.text('再次确认清理'), findsOneWidget);
    expect(find.textContaining('永久清理本机的“整理错题”及其附件'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '清理'));
    await settle(tester);

    expect(
      await tester.runAsync(() => scope!.testing.tasks.byId(itemId)),
      isNull,
      reason: '两次确认之后正文清空，只留一条不显示的墓碑',
    );
    expect(find.text('整理错题'), findsNothing);
    expect(find.text('回收站是空的'), findsOneWidget);
  });

  testWidgets('材料详情删除之后进入回收站', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      final id = await scope!.library.material.create(
        title: '待删讲义',
        kind: MaterialSourceKind.text,
      );
      await scope!.library.material.addPage(
        materialId: id,
        pageNo: 1,
        content: '一页原文。',
      );
    });
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabMaterials).hitTestable());
    await settle(tester);
    await tester.tap(find.text('待删讲义'));
    await pumpUntil(tester, find.text('1 / 1 页'));
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
      ),
    );
    await pumpUntil(tester, find.text('删除材料'));
    await tester.tap(find.text('删除材料'));
    await settle(tester);
    expect(find.text('删除「待删讲义」'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '删除'));
    await settle(tester);
    expect(find.text('待删讲义'), findsNothing);

    await openMineEntry(tester, '回收站');
    expect(find.text('待删讲义'), findsOneWidget);
    final left = await tester.runAsync(() => scope!.data.trash.entries());
    expect(left, hasLength(1));
    expect(left!.single.detail, '1 页');
  });

  testWidgets('题目删除之后进入回收站，还原后回到题目页', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() => scope!.chat.learning.capture(stem: '待删例题'));
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    await tester.longPress(find.text('待删例题'));
    await settle(tester);
    await tester.tap(find.text('删除题目'));
    await settle(tester);
    expect(find.text('删除「待删例题」'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '删除'));
    await settle(tester);

    await openMineEntry(tester, '回收站');
    expect(find.text('待删例题'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '还原').first);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await pumpUntil(tester, find.text('待删例题'));
  });
}

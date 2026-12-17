import 'dart:convert';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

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

  testWidgets('更正记录按目标页面精确匹配，不把别处载荷里的同名字符串算进来', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      final material = scope!.library.material;
      final materialId = await material.create(title: '更正记录讲义');
      final pageOneId = await material.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '第一页原文。',
      );
      final pageTwoId = await material.addPage(
        materialId: materialId,
        pageNo: 2,
        content: '第二页原文。',
      );
      await material.correctPage(
        page: (await material.page(materialId, 1))!,
        corrected: '第一页更正。',
      );
      await material.correctPage(
        page: (await material.page(materialId, 2))!,
        corrected: '第二页更正。',
      );
      // 这条回执指向第 2 页，但载荷正文里带着第 1 页的编号；按原始 JSON 子串
      // 匹配会把这条记录误算到第 1 页的更正记录里。
      await scope!.testing.receipts.create(
        actionKind: 'correct_material_page',
        summary: '另一页的更正记录',
        undoPayloadJson: jsonEncode({
          'table': 'material_page',
          'row_id': pageTwoId,
          'content': pageOneId,
        }),
      );
    });

    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabMaterials).hitTestable());
    await settle(tester);
    await pumpUntil(tester, find.text('更正记录讲义'));
    await tester.tap(find.text('更正记录讲义'));
    await pumpUntil(tester, find.text('第一页更正。'));

    final pageCard = find.ancestor(
      of: find.text('第 1 页'),
      matching: find.byType(forui.FCard),
    );
    await tester.tap(
      find.descendant(
        of: pageCard.first,
        matching: find.byWidgetPredicate(
          (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
        ),
      ),
    );
    await pumpUntil(tester, find.text('更正记录'));
    await tester.tap(find.text('更正记录'));
    await pumpUntil(tester, find.text('第 1 页的更正记录'));

    expect(find.text('更正材料第 1 页'), findsOneWidget);
    expect(find.text('更正材料第 2 页'), findsNothing);
    expect(find.text('另一页的更正记录'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

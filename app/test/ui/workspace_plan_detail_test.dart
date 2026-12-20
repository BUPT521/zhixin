import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/features/navigation.dart';
import 'package:zhixin/ui/features/now_page.dart';

import 'workspace_support.dart';

/// 从首页或查找结果直接打开事项操作面板：查不到时给出提示且不弹面板。
void main() {
  registerWorkspaceTests();

  testWidgets('查不到这条事项时不打开操作面板并给出提示', (tester) async {
    await openApp(tester);
    final context = tester.element(find.byType(NowPage));
    await tester.runAsync(() => openPlanDetail(context, '已删除的事项'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('完成事项'), findsNothing);
    expect(find.text('没有找到这项事项，它可能已经被删除。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('存在事项时直接弹出操作面板，不先推入薄壳详情页', (tester) async {
    await openApp(tester);
    final itemId = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '直接弹面板的事项'),
    ))!;
    final context = tester.element(find.byType(NowPage));
    openPlanDetail(context, itemId);
    await settle(tester);

    expect(find.text('直接弹面板的事项'), findsOneWidget);
    expect(find.text('完成事项'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

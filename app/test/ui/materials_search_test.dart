import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/features/records_search_panel.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 材料相关的查找入口（02 第 3.14 节）。
///
/// 材料页签上方的搜索入口与学习记录共用一条，点开进入同一个查找页，材料不再
/// 在列表里就地筛选；材料详情在本材料内搜索正文，显示第几处与共几处并滚到
/// 对应页。查找全部在本机完成，不调用模型。
void main() {
  registerWorkspaceTests();

  /// 轮询到目标控件出现；读取与回填都在后台完成，不能依赖 pumpAndSettle。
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

  /// 等首页读取收尾：数据库访问在应用根里排队，读还没结束时直接写库会一直
  /// 等独占权限；写种子又必须在界面之外运行，所以先把界面上的读取放完。
  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
  }

  Future<void> openApp(WidgetTester tester) async {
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
  }

  /// 进入记录页的材料页签；材料列表在第一次切到这一栏时建出来。
  Future<void> openMaterialsTab(WidgetTester tester) async {
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabMaterials).hitTestable());
    await settle(tester);
  }

  testWidgets('材料页签的搜索入口和学习记录一样打开查找页', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.testing.materials.create(title: '概率论讲义');
    });
    await openMaterialsTab(tester);
    await pumpUntil(tester, find.text('概率论讲义'));

    // 材料列表里不再有自己的搜索框，页签上方那条与学习记录共用。
    expect(find.byKey(const ValueKey('materials-search-entry')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('records-search-entry')));
    await pumpUntil(tester, find.byType(RecordsSearchPanel));
    expect(tester.takeException(), isNull);
  });

  testWidgets('材料详情可以在本材料内搜索正文并上一处、下一处定位', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final id = await scope!.testing.materials.create(title: '导数讲义');
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 1,
        content: '导数的定义是函数在一点附近的变化率。导数可以看作切线斜率。',
      );
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 2,
        content: '求导法则：常数的导数为零。',
      );
      await scope!.testing.materials.addPage(
        materialId: id,
        pageNo: 3,
        content: '导数的几何意义是切线斜率。',
      );
      return id;
    });
    await openMaterialsTab(tester);
    await pumpUntil(tester, find.text('导数讲义'));
    await tester.tap(find.text('导数讲义'));
    await pumpUntil(tester, find.textContaining('导数的定义'));

    // 页内查找收在顶栏的更多菜单里。
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
      ),
    );
    await pumpUntil(tester, find.text('页内查找'));
    await tester.tap(find.text('页内查找'));
    await pumpUntil(tester, find.byKey(const ValueKey('material-find-entry')));
    final entryRect = tester.getRect(
      find.byKey(const ValueKey('material-find-entry')),
    );
    final closeRect = tester.getRect(
      find.byWidgetPredicate(
        (widget) => widget is ZhixinIconButton && widget.tooltip == '关闭查找',
      ),
    );
    expect(closeRect.left - entryRect.right, greaterThanOrEqualTo(4));

    final findField = find.descendant(
      of: find.byKey(const ValueKey('material-find-entry')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(findField, '导数');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntil(tester, find.text('第 1 处 / 共 4 处'));
    await settle(tester);

    // 命中处有可见的高亮：正文按命中位置切成带底色的片段。
    final highlighted = tester
        .widgetList<Text>(find.byType(Text))
        .expand(
          (widget) =>
              (widget.textSpan as TextSpan?)?.children ?? const <InlineSpan>[],
        )
        .where((span) => span.style?.backgroundColor != null);
    expect(highlighted, isNotEmpty);

    // 下一处把当前序号向前推，并滚到对应的页。
    await tester.tap(find.byIcon(FLucideIcons.chevronDown));
    await settle(tester);
    expect(find.text('第 2 处 / 共 4 处'), findsOneWidget);
    await tester.tap(find.byIcon(FLucideIcons.chevronDown));
    await settle(tester);
    expect(find.text('第 3 处 / 共 4 处'), findsOneWidget);
    await tester.tap(find.byIcon(FLucideIcons.chevronDown));
    await settle(tester);
    expect(find.text('第 4 处 / 共 4 处'), findsOneWidget);
    // 第 4 处在第 3 页，跳页之后这一页的原文显示在屏幕内，页码与进度同步。
    expect(find.text('3 / 3 页'), findsOneWidget);
    expect(find.text('导数的几何意义是切线斜率。'), findsOneWidget);
    final pageThree = find.text('第 3 页');
    expect(pageThree, findsOneWidget);
    final top = tester.getTopLeft(pageThree).dy;
    expect(top, greaterThan(0));
    expect(top, lessThan(1400));

    // 上一处回到第 3 处，仍在第 3 页。
    await tester.tap(find.byIcon(FLucideIcons.chevronUp));
    await settle(tester);
    expect(find.text('第 3 处 / 共 4 处'), findsOneWidget);

    // 搜不到时保留查询并给清除，清除之后正文回到不带高亮的原样。
    final query = '不存在的词' * 80;
    await tester.enterText(findField, query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntil(tester, find.text('没有找到匹配的正文'));
    expect(tester.widget<EditableText>(findField).controller.text, query);
    expect(find.text('清除查找'), findsOneWidget);
    await tester.tap(find.text('清除查找'));
    await settle(tester);
    expect(find.textContaining('共 4 处'), findsNothing);
    expect(find.byKey(const ValueKey('material-find-entry')), findsNothing);
    // 清除查找之后正文回到不带高亮的原样，选中交给列表外层的同一个选择区。
    expect(find.byType(SelectionArea), findsWidgets);
    final plain = tester
        .widgetList<Text>(find.byType(Text))
        .expand(
          (widget) =>
              (widget.textSpan as TextSpan?)?.children ?? const <InlineSpan>[],
        )
        .where((span) => span.style?.backgroundColor != null);
    expect(plain, isEmpty);
    expect(tester.takeException(), isNull);
  });
}

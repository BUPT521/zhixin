import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_sheet.dart';
import 'package:zhixin/ui/design/zhixin_sheet_options.dart';
import 'package:zhixin/ui/shared/goal_picker.dart';

import '../support/ui_harness.dart';

/// 底部面板里的选项写法：标签归属的一组单选（全部、无归属与每门标签）、行的
/// 选中与禁用两种状态、分组标题的第一组不留白，以及标题右侧的“清除”。
void main() {
  const goals = [Tag(id: 'g1', title: '数学'), Tag(id: 'g2', title: '英语')];

  /// 宿主只给一页普通背景：这些控件在面板里与在页面里的排版相同。
  Widget host(Widget child, {bool dark = false}) => pageHost(
    Scaffold(
      body: Padding(padding: const EdgeInsets.all(16), child: child),
    ),
    scaffold: true,
    dark: dark,
  );

  Finder option(String keyPrefix, String suffix) =>
      find.byKey(ValueKey('$keyPrefix-$suffix'));

  Finder checkIn(String keyPrefix, String suffix) => find.descendant(
    of: option(keyPrefix, suffix),
    matching: find.byIcon(FLucideIcons.check),
  );

  Widget group({
    String? goalId,
    bool unassignedOnly = false,
    ValueChanged<GoalFilterChoice>? onSelected,
  }) => ZhixinSheetGoalGroup(
    goals: goals,
    goalId: goalId,
    unassignedOnly: unassignedOnly,
    keyPrefix: 'plan-filter-goal',
    onSelected: onSelected ?? (_) {},
  );

  testWidgets('标签组的选项依次是全部、无归属与每门标签', (tester) async {
    await tester.pumpWidget(host(group()));

    final titles = tester
        .widgetList<ZhixinSheetOption>(find.byType(ZhixinSheetOption))
        .map((option) => option.title);
    expect(titles, ['全部', goalUnassigned, '数学', '英语']);
    expect(option('plan-filter-goal', 'all'), findsOneWidget);
    expect(option('plan-filter-goal', 'unassigned'), findsOneWidget);
    expect(option('plan-filter-goal', 'g1'), findsOneWidget);
    expect(option('plan-filter-goal', 'g2'), findsOneWidget);
  });

  testWidgets('选中“全部”时只有那一行打勾', (tester) async {
    await tester.pumpWidget(host(group()));

    expect(checkIn('plan-filter-goal', 'all'), findsOneWidget);
    expect(checkIn('plan-filter-goal', 'unassigned'), findsNothing);
    expect(checkIn('plan-filter-goal', 'g1'), findsNothing);
    expect(checkIn('plan-filter-goal', 'g2'), findsNothing);
  });

  testWidgets('选中“无归属”或某门标签时对勾跟到那一行', (tester) async {
    await tester.pumpWidget(host(group(unassignedOnly: true)));

    expect(checkIn('plan-filter-goal', 'unassigned'), findsOneWidget);
    expect(checkIn('plan-filter-goal', 'all'), findsNothing);

    await tester.pumpWidget(host(group(goalId: 'g2')));
    expect(checkIn('plan-filter-goal', 'g2'), findsOneWidget);
    expect(checkIn('plan-filter-goal', 'g1'), findsNothing);
  });

  testWidgets('点选项回传对应的归属条件', (tester) async {
    final picked = <GoalFilterChoice>[];
    await tester.pumpWidget(host(group(onSelected: picked.add)));

    await tester.tap(option('plan-filter-goal', 'unassigned'));
    await tester.tap(option('plan-filter-goal', 'g2'));
    await tester.tap(option('plan-filter-goal', 'all'));

    expect(picked, [
      (goalId: null, unassigned: true),
      (goalId: 'g2', unassigned: false),
      (goalId: null, unassigned: false),
    ]);
  });

  /// 选中行铺的底色：主色按外观取一档很低的透明度。
  ///
  /// 深浅两套要分别起一棵新的控件树：同一次用例里换外观不会重建根上的 Forui
  /// 主题，第二棵树读到的仍是第一棵的亮度。
  Future<void> expectHighlight(
    WidgetTester tester, {
    required bool dark,
  }) async {
    await tester.pumpWidget(host(group(unassignedOnly: true), dark: dark));
    final theme = tester.element(find.byType(ZhixinSheetGoalGroup)).zhixin;
    final boxes = tester
        .widgetList<ColoredBox>(
          find.descendant(
            of: option('plan-filter-goal', 'unassigned'),
            matching: find.byType(ColoredBox),
          ),
        )
        .map((box) => box.color)
        .toList();
    expect(
      boxes,
      contains(theme.colors.primary.withValues(alpha: dark ? 0.13 : 0.07)),
      reason: '选中行用主色铺一层很淡的底',
    );
  }

  testWidgets('浅色下选中行铺一层很淡的主色底', (tester) async {
    await expectHighlight(tester, dark: false);
  });

  testWidgets('深色下选中行的主色底比浅色重一档', (tester) async {
    await expectHighlight(tester, dark: true);
  });

  testWidgets('不可点的选项不给回调，标题改用次要文字色', (tester) async {
    await tester.pumpWidget(
      host(
        ZhixinSheetOption(title: '尚未准备好', subtitle: '等同步完成后再选', onPress: null),
      ),
    );
    final theme = tester.element(find.byType(ZhixinSheetOption)).zhixin;

    expect(
      tester.widget<Text>(find.text('尚未准备好')).style?.color,
      theme.colors.onSurfaceVariant,
    );
    expect(
      tester.widget<Text>(find.text('等同步完成后再选')).maxLines,
      2,
      reason: '说明最多两行，长文案不把行撑高',
    );

    await tester.tap(find.byType(ZhixinSheetOption));
    await tester.pump();
    expect(
      tester.widget<Text>(find.text('尚未准备好')).style?.color,
      theme.colors.onSurfaceVariant,
      reason: '按下之后没有变化：这一行本来就没有可点动作',
    );
  });

  testWidgets('可点的选项按下时回传一次', (tester) async {
    var pressed = 0;
    await tester.pumpWidget(
      host(ZhixinSheetOption(title: '从相册选择', onPress: () => pressed++)),
    );

    await tester.tap(find.text('从相册选择'));
    await tester.pump();
    expect(pressed, 1);
    expect(
      find.descendant(
        of: find.byType(ZhixinSheetOption),
        matching: find.byIcon(FLucideIcons.check),
      ),
      findsNothing,
      reason: '未选中的行不画对勾',
    );
  });

  testWidgets('分组标题的第一组不留上方的间隔', (tester) async {
    await tester.pumpWidget(
      host(
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: const [
            ZhixinSheetSection(title: '第一组', first: true),
            ZhixinSheetSection(title: '第二组', description: '说明一句'),
          ],
        ),
      ),
    );
    final theme = tester.element(find.byType(ZhixinSheetSection).first).zhixin;

    final firstGap =
        tester.getTopLeft(find.text('第一组')).dy -
        tester.getTopLeft(find.byType(ZhixinSheetSection).at(0)).dy;
    final secondGap =
        tester.getTopLeft(find.text('第二组')).dy -
        tester.getTopLeft(find.byType(ZhixinSheetSection).at(1)).dy;

    expect(firstGap, closeTo(0, 0.01), reason: '第一组贴着上一块内容，不再留一档');
    expect(secondGap, closeTo(theme.space.lg, 0.01));
    expect(find.text('说明一句'), findsOneWidget);
  });

  testWidgets('清除按钮先收起面板再清掉筛选条件', (tester) async {
    var cleared = 0;
    await tester.pumpWidget(
      pageHost(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showZhixinSheet<void>(
                  context: context,
                  title: '筛选记录',
                  trailing: ZhixinSheetClearButton(onCleared: () => cleared++),
                  builder: (_) => const Text('面板内容'),
                ),
                child: const Text('打开筛选'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开筛选'));
    await tester.pumpAndSettle();
    expect(find.text('面板内容'), findsOneWidget);

    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();

    expect(find.text('面板内容'), findsNothing, reason: '按钮自己把面板收起');
    expect(cleared, 1, reason: '面板收起之后才通知调用方清条件');
  });
}

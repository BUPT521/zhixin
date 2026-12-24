import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/companion_badge.dart';
import 'package:zhixin/ui/design/keyboard_inset.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_checkbox.dart';
import 'package:zhixin/ui/design/zhixin_chip.dart';

/// 几个小组件的行为：勾选框的标签与禁用、新讨论光环在减少动态效果与高对比度
/// 下的退让、键盘高度通知只在数值变化时发出，以及筛选条件行的清除入口。
void main() {
  Widget host(
    Widget child, {
    bool reduceMotion = false,
    bool highContrast = false,
  }) => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      theme: zhixinTheme,
      builder: (context, home) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: reduceMotion, highContrast: highContrast),
        child: home!,
      ),
      home: Scaffold(body: Center(child: child)),
    ),
  );

  testWidgets('带标签的勾选框把标签染成正文色，点一下回传取反后的值', (tester) async {
    var value = false;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, setState) => ZhixinCheckbox(
            value: value,
            onChange: (next) => setState(() => value = next),
            label: const Text('同时发送材料'),
          ),
        ),
      ),
    );
    final theme = tester.element(find.byType(ZhixinCheckbox)).zhixin;

    expect(find.text('同时发送材料'), findsOneWidget);
    expect(
      tester
          .renderObject<RenderParagraph>(find.text('同时发送材料'))
          .text
          .style
          ?.color,
      theme.colors.onSurface,
      reason: '标签与开关用同一档正文色，在卡片上读得清',
    );
    expect(tester.getSize(find.byType(ZhixinCheckbox)).height, greaterThan(0));

    await tester.tap(find.text('同时发送材料'));
    await tester.pumpAndSettle();
    expect(value, isTrue, reason: '点整行（含标签）就把勾选翻过来');
  });

  testWidgets('没有可改动作的勾选框保持原值，点不动', (tester) async {
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, setState) => ZhixinCheckbox(
            value: true,
            onChange: null,
            label: const Text('已发送的材料'),
          ),
        ),
      ),
    );
    expect(
      tester.widget<forui.FCheckbox>(find.byType(forui.FCheckbox)).onChange,
      isNull,
    );

    await tester.tap(find.text('已发送的材料'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<forui.FCheckbox>(find.byType(forui.FCheckbox)).value,
      isTrue,
      reason: '回调为空时整行不可点，值不会被翻掉',
    );
  });

  Finder ringOfBadge() => find.descendant(
    of: find.byType(CompanionBadge),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).shape == BoxShape.circle,
    ),
  );

  testWidgets('光环只缩放装饰：动画期间变形，落定后不再套变换', (tester) async {
    await tester.pumpWidget(
      host(
        const CompanionBadge(
          child: SizedBox(key: ValueKey('badge-child'), width: 48, height: 48),
        ),
      ),
    );
    final badgeRect = tester.getRect(find.byType(CompanionBadge));
    final childRect = tester.getRect(find.byKey(const ValueKey('badge-child')));
    expect(badgeRect, childRect, reason: '中心图标与点击范围不变，只放装饰');

    await tester.pump(const Duration(milliseconds: 60));
    expect(
      find.descendant(
        of: find.byType(CompanionBadge),
        matching: find.byType(Transform),
      ),
      findsOneWidget,
      reason: '入场时光环从 0.84 放大到 1',
    );
    expect(ringOfBadge(), findsOneWidget);

    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(CompanionBadge),
        matching: find.byType(Transform),
      ),
      findsNothing,
      reason: '到位后缩放为 1，不再多套一层变换',
    );
    expect(ringOfBadge(), findsOneWidget);
    expect(tester.getRect(find.byType(CompanionBadge)), badgeRect);
  });

  testWidgets('减少动态效果时光环一次到位，不播入场动画', (tester) async {
    await tester.pumpWidget(
      host(
        const CompanionBadge(child: SizedBox(width: 48, height: 48)),
        reduceMotion: true,
      ),
    );

    expect(
      find.byType(TweenAnimationBuilder<double>),
      findsNothing,
      reason: '不播入场动画，直接画满亮度的光环',
    );
    expect(ringOfBadge(), findsOneWidget);
  });

  testWidgets('高对比度下不画光环，只留中心图标', (tester) async {
    await tester.pumpWidget(
      host(
        const CompanionBadge(child: SizedBox(width: 48, height: 48)),
        highContrast: true,
      ),
    );

    expect(ringOfBadge(), findsNothing);
    expect(find.byType(CompanionBadge), findsOneWidget);
  });

  testWidgets('键盘高度与静息停靠位任一变化才通知依赖方', (tester) async {
    var builds = 0;
    double? seenHeight;
    double? seenResting;

    // 子控件要复用同一个实例：否则每次 pumpWidget 都会整棵重建，量不出通知。
    final child = Builder(
      builder: (context) {
        builds++;
        final scope = KeyboardInsetScope.maybeOf(context);
        seenHeight = scope?.height;
        seenResting = scope?.restingBottom;
        return Text('键盘 ${(scope?.height ?? -1).round()}');
      },
    );
    Widget tree(double height, double resting) => host(
      KeyboardInsetScope(height: height, restingBottom: resting, child: child),
    );

    await tester.pumpWidget(tree(0, 12));
    expect(builds, 1);
    expect(seenHeight, 0);
    expect(seenResting, 12);
    expect(find.text('键盘 0'), findsOneWidget);

    await tester.pumpWidget(tree(0, 12));
    expect(builds, 1, reason: '当帧高度与静息位都没变，依赖方不逐帧重建');

    await tester.pumpWidget(tree(260, 12));
    expect(builds, 2, reason: '键盘升起当帧高度变化，通知依赖方');
    expect(find.text('键盘 260'), findsOneWidget);

    await tester.pumpWidget(tree(0, 20));
    expect(builds, 3, reason: '键盘收起后静息停靠位变化也要通知');
    expect(seenResting, 20);
    expect(find.text('键盘 0'), findsOneWidget);
  });

  testWidgets('不在键盘高度作用域内时读不到当帧高度', (tester) async {
    double? seen = -1;
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) {
            seen = KeyboardInsetScope.maybeOf(context)?.height;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(seen, isNull);
  });

  testWidgets('筛选胶囊的可点区域高 48，相邻两枚之间没有空隙', (tester) async {
    final taps = <String>[];
    await tester.pumpWidget(
      host(
        ZhixinChipBar(
          children: [
            ZhixinChip(label: '标签', onPressed: () => taps.add('标签')),
            ZhixinChip(
              label: '掌握度',
              menu: true,
              selected: true,
              onPressed: () => taps.add('掌握度'),
            ),
          ],
        ),
      ),
    );

    final first = tester.getRect(find.byType(ZhixinChip).first);
    final second = tester.getRect(find.byType(ZhixinChip).last);
    expect(first.height, 48);
    expect(first.right, second.left);
    expect(find.byIcon(FLucideIcons.chevronDown), findsOneWidget);

    // 可见的胶囊只有 36 高：点在它外面的上沿与两枚之间也算点中。
    await tester.tapAt(first.topCenter + const Offset(0, 1));
    await tester.tapAt(second.centerLeft + const Offset(1, 0));
    await tester.pumpAndSettle();
    expect(taps, ['标签', '掌握度']);
  });

  testWidgets('筛选胶囊的长标签截断，切换选中时宽度不变', (tester) async {
    Future<double> widthOf({required bool selected}) async {
      await tester.pumpWidget(
        host(
          ZhixinChipBar(
            children: [
              ZhixinChip(
                label: '一份名字特别长的概率论与数理统计期末复习讲义第三版修订',
                selected: selected,
                onPressed: () {},
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.getSize(find.byType(ZhixinChip)).width;
    }

    final idle = await widthOf(selected: false);
    expect(idle, lessThanOrEqualTo(260));
    expect(await widthOf(selected: true), idle);
    expect(tester.takeException(), isNull);
  });
}

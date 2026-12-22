import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/ui_harness.dart';

/// 分组卡片的边角：文字动作的图标、行首图标的让开宽度与语气、等数据出现的行
/// 带来的分隔线、切片首尾行的圆角，以及标签行的换行。
void main() {
  final colors = zhixinForuiTheme.extension<ZhixinTheme>().colors;

  testWidgets('文字动作可以带小图标，不可点时取次要文字色', (tester) async {
    var pressed = 0;
    await tester.pumpWidget(
      pageHost(
        SectionLink(
          label: '查看全部',
          icon: FLucideIcons.chevronRight,
          onPressed: () => pressed++,
        ),
        scaffold: true,
      ),
    );
    expect(find.byIcon(FLucideIcons.chevronRight), findsOneWidget);
    expect(tester.widget<Text>(find.text('查看全部')).style?.color, colors.primary);

    await tester.tap(find.text('查看全部'));
    await tester.pumpAndSettle();
    expect(pressed, 1);

    await tester.pumpWidget(
      pageHost(
        const SectionLink(label: '查看全部', onPressed: null),
        scaffold: true,
      ),
    );
    expect(
      tester.widget<Text>(find.text('查看全部')).style?.color,
      colors.onSurfaceVariant,
      reason: '没有可点动作时文字退回次要色',
    );
    expect(find.byIcon(FLucideIcons.chevronRight), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行首图标的让开宽度由行内边距、图标边长与图标后间距算出', (tester) async {
    await tester.pumpWidget(
      pageHost(const SizedBox(key: ValueKey('probe')), scaffold: true),
    );
    final context = tester.element(find.byKey(const ValueKey('probe')));
    final theme = context.zhixin;
    expect(
      LeadingIcon.indent(theme),
      theme.space.lg + LeadingIcon.defaultSize + theme.space.md,
    );
    expect(
      LeadingIcon.indent(theme, size: 40),
      theme.space.lg + 40 + theme.space.md,
    );
    expect(LeadingIcon.indentOf(context), LeadingIcon.indent(theme));
    expect(
      LeadingIcon.indentOf(context, size: 40),
      LeadingIcon.indent(theme, size: 40),
    );
  });

  testWidgets('行首图标按语气取底色与前景色，留意色与主色不是同一档', (tester) async {
    ShapeDecoration decorationOf() =>
        tester
                .widget<Container>(
                  find.descendant(
                    of: find.byType(LeadingIcon),
                    matching: find.byType(Container),
                  ),
                )
                .decoration
            as ShapeDecoration;

    Color? iconColorOf() => tester
        .widget<Icon>(
          find.descendant(
            of: find.byType(LeadingIcon),
            matching: find.byType(Icon),
          ),
        )
        .color;

    for (final (tone, background, foreground) in [
      (TagTone.accent, colors.primaryContainer, colors.onPrimaryContainer),
      (
        TagTone.attention,
        colors.attentionContainer,
        colors.onAttentionContainer,
      ),
      (TagTone.neutral, colors.surfaceContainerHigh, colors.onSurface),
      (TagTone.muted, colors.surfaceContainerHigh, colors.onSurfaceVariant),
    ]) {
      await tester.pumpWidget(
        pageHost(
          LeadingIcon(FLucideIcons.notebookPen, tone: tone),
          scaffold: true,
        ),
      );
      expect(decorationOf().color, background, reason: '${tone.name} 的底色');
      expect(iconColorOf(), foreground, reason: '${tone.name} 的前景色');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('等数据出现的行显示时，与上方的分隔线一起出现', (tester) async {
    Widget card({required bool signedIn}) => pageHost(
      GroupCard(
        children: [
          GroupRow(title: '第一行', onPress: () {}),
          GroupReveal(
            visible: signedIn,
            child: GroupRow(title: '云端备份', onPress: () {}),
          ),
        ],
      ),
      scaffold: true,
    );

    // 收起时这一行不建、不占位置，也不在下面那行上方留下一条线。
    await tester.pumpWidget(card(signedIn: false));
    expect(find.text('云端备份'), findsNothing);
    expect(find.byType(HairlineDivider), findsNothing);

    await tester.pumpWidget(card(signedIn: true));
    await tester.pumpAndSettle();
    expect(find.text('云端备份'), findsOneWidget);
    final divider = tester.widget<HairlineDivider>(
      find.byType(HairlineDivider),
    );
    expect(
      divider.indent,
      LeadingIcon.indent(
        tester.element(find.text('云端备份')).zhixin,
        size: GroupRow.iconSize,
      ),
      reason: '默认行首是单色图标，分隔线按它的宽度从标题文字起排',
    );
    expect(
      tester.getTopLeft(find.byType(HairlineDivider)).dy,
      lessThan(tester.getTopLeft(find.text('云端备份')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('等数据出现的行单独用时也按高度展开与收起', (tester) async {
    Widget row({required bool visible}) => pageHost(
      GroupReveal(visible: visible, child: const Text('云端备份')),
      scaffold: true,
    );

    await tester.pumpWidget(row(visible: false));
    expect(find.text('云端备份'), findsNothing);

    await tester.pumpWidget(row(visible: true));
    await tester.pumpAndSettle();
    expect(find.text('云端备份'), findsOneWidget);

    await tester.pumpWidget(row(visible: false));
    await tester.pumpAndSettle();
    expect(find.text('云端备份'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行首换成更大的图标时，分隔线让开的宽度由调用方给出', (tester) async {
    await tester.pumpWidget(
      pageHost(
        GroupCard(
          dividerIndent: 72,
          children: [
            GroupRow(
              leading: const LeadingIcon(FLucideIcons.notebookPen),
              title: '期末复习',
              onPress: () {},
            ),
            GroupRow(title: '第二行', onPress: () {}),
          ],
        ),
        scaffold: true,
      ),
    );
    expect(
      tester.widget<HairlineDivider>(find.byType(HairlineDivider)).indent,
      72,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('切片只有一行时画整块圆角，首尾行各裁一半，中间行不裁', (tester) async {
    final theme = zhixinForuiTheme.extension<ZhixinTheme>();
    BorderRadiusGeometry clipOf() => tester
        .widget<ClipRSuperellipse>(find.byType(ClipRSuperellipse))
        .borderRadius;

    await tester.pumpWidget(
      pageHost(
        const GroupCardSlice(index: 0, count: 1, child: Text('唯一一行')),
        scaffold: true,
      ),
    );
    expect(find.byType(HairlineDivider), findsNothing, reason: '只有一行不分隔');
    expect(clipOf(), theme.radius.card);

    await tester.pumpWidget(
      pageHost(
        const GroupCardSlice(index: 0, count: 3, child: Text('首行')),
        scaffold: true,
      ),
    );
    expect(
      clipOf(),
      BorderRadius.only(
        topLeft: theme.radius.card.topLeft,
        topRight: theme.radius.card.topRight,
      ),
    );
    expect(find.byType(HairlineDivider), findsNothing);

    await tester.pumpWidget(
      pageHost(
        const GroupCardSlice(index: 1, count: 3, child: Text('中间行')),
        scaffold: true,
      ),
    );
    expect(find.byType(HairlineDivider), findsOneWidget);
    expect(
      tester.widget<HairlineDivider>(find.byType(HairlineDivider)).indent,
      LeadingIcon.indent(theme, size: GroupRow.iconSize),
    );
    expect(find.byType(ClipRSuperellipse), findsNothing, reason: '中间一行是矩形');

    await tester.pumpWidget(
      pageHost(
        const GroupCardSlice(index: 2, count: 3, child: Text('末行')),
        scaffold: true,
      ),
    );
    expect(
      clipOf(),
      BorderRadius.only(
        bottomLeft: theme.radius.card.bottomLeft,
        bottomRight: theme.radius.card.bottomRight,
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('浮层菜单行可以带行首控件，说明与选中标记都排在同一行', (tester) async {
    await tester.pumpWidget(
      pageHost(
        forui.FTileGroup(
          children: [
            GroupMenuRow(
              title: '拍摄照片',
              leading: const Icon(FLucideIcons.camera),
              subtitle: '最近的照片',
              selected: true,
              onPress: () {},
            ),
          ],
        ),
        scaffold: true,
      ),
    );
    expect(find.byIcon(FLucideIcons.camera), findsOneWidget);
    expect(find.text('最近的照片'), findsOneWidget);
    expect(find.byIcon(FLucideIcons.check), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('标签行放不下时换行，每个标签仍写全自己的文字', (tester) async {
    await tester.pumpWidget(
      pageHost(
        const SizedBox(
          width: 60,
          child: TagRow(
            children: [StatusTag('题目'), StatusTag('已掌握'), StatusTag('优先')],
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('题目'), findsOneWidget);
    expect(find.text('已掌握'), findsOneWidget);
    expect(find.text('优先'), findsOneWidget);
    // 一行放不下三个标签：后两个各占一行往下排。
    final first = tester.getTopLeft(find.text('题目')).dy;
    final second = tester.getTopLeft(find.text('已掌握')).dy;
    final third = tester.getTopLeft(find.text('优先')).dy;
    expect(second, greaterThan(first));
    expect(third, greaterThan(second));
    expect(tester.takeException(), isNull);
  });

  testWidgets('暗淡标签画一圈描边，其余语气不画边', (tester) async {
    ShapeDecoration tagDecoration() =>
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(StatusTag),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as ShapeDecoration;

    await tester.pumpWidget(
      pageHost(const StatusTag('已结束', tone: TagTone.muted), scaffold: true),
    );
    expect(
      (tagDecoration().shape as RoundedSuperellipseBorder).side.color,
      colors.outlineVariant,
    );

    await tester.pumpWidget(
      pageHost(const StatusTag('进行中', tone: TagTone.accent), scaffold: true),
    );
    expect(
      (tagDecoration().shape as RoundedSuperellipseBorder).side,
      BorderSide.none,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('状态标签可以带图标，不换说法时直接画文字', (tester) async {
    await tester.pumpWidget(
      pageHost(
        const StatusTag(
          '草稿',
          tone: TagTone.attention,
          icon: FLucideIcons.clock,
          animated: false,
        ),
        scaffold: true,
      ),
    );
    expect(find.text('草稿'), findsOneWidget);
    expect(find.byIcon(FLucideIcons.clock), findsOneWidget);
    expect(find.byType(AnimatedSwitcher), findsNothing, reason: '文字不变时不挂切换动画');

    final shape =
        (tester
                        .widget<DecoratedBox>(
                          find
                              .descendant(
                                of: find.byType(StatusTag),
                                matching: find.byType(DecoratedBox),
                              )
                              .first,
                        )
                        .decoration
                    as ShapeDecoration)
                .shape
            as RoundedSuperellipseBorder;
    expect(shape.side, BorderSide.none);
    expect(tester.takeException(), isNull);
  });
}

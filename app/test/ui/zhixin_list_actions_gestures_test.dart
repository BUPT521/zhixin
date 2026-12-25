import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';

/// 列表行的快捷动作与长按菜单：行内左右滑的底色、图标与文字，破坏性动作，
/// 减少动态效果时的归位，以及菜单遮罩与按行位置摆放的缩放中心。
Widget _host(Widget child, {bool reduceMotion = false}) => MaterialApp(
  theme: zhixinTheme,
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: forui.FTheme(data: zhixinForuiTheme, child: home!),
  ),
  home: Scaffold(body: child),
);

const _rowKey = ValueKey('row');

Widget _row({
  ZhixinSwipeAction? leading,
  ZhixinSwipeAction? trailing,
  List<ZhixinContextAction> actions = const [],
  String title = '行内容',
}) => ZhixinInteractiveRow(
  rowKey: _rowKey,
  previewTitle: '预览标题',
  leadingSwipe: leading,
  trailingSwipe: trailing,
  contextActions: actions,
  child: SizedBox(height: 56, child: Center(child: Text(title))),
);

void main() {
  testWidgets('向左滑出行尾动作时铺主色警示底，文字在图标左侧，越过阈值触发', (tester) async {
    var triggered = 0;
    await tester.pumpWidget(
      _host(
        Center(
          child: SizedBox(
            width: 400,
            child: _row(
              trailing: ZhixinSwipeAction(
                label: '删除',
                icon: FLucideIcons.trash2,
                destructive: true,
                onTriggered: () => triggered++,
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('行内容')),
    );
    await gesture.moveBy(const Offset(-230, 0));
    await tester.pump();

    // 破坏性动作的底色取错误色，标签排在图标左边。
    final colored = tester
        .widgetList<Container>(find.byType(Container))
        .where((container) => container.color != null)
        .map((container) => container.color);
    expect(colored, contains(zhixinTheme.colorScheme.error));
    expect(find.text('删除'), findsOneWidget);
    expect(
      tester.getCenter(find.text('删除')).dx,
      lessThan(tester.getCenter(find.byIcon(FLucideIcons.trash2)).dx),
      reason: '行尾动作靠右，文字排在图标内侧',
    );

    await gesture.up();
    await tester.pumpAndSettle();
    expect(triggered, 1);
  });

  testWidgets('只有行尾动作时往右划不跟手，也不触发任何动作', (tester) async {
    await tester.pumpWidget(
      _host(
        Center(
          child: SizedBox(
            width: 400,
            child: _row(
              trailing: ZhixinSwipeAction(
                label: '删除',
                icon: FLucideIcons.trash2,
                onTriggered: () {},
              ),
            ),
          ),
        ),
      ),
    );
    final resting = tester.getTopLeft(find.text('行内容'));

    // 这一行只能往左滑：往右的位移被挡回零，行不跟着手指走。
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('行内容')),
    );
    await gesture.moveBy(const Offset(90, 0));
    await tester.pump();
    expect(tester.getTopLeft(find.text('行内容')), resting);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('行内容')), resting);
  });

  testWidgets('减少动态效果时松手直接归位，不播回弹弹簧', (tester) async {
    var triggered = 0;
    await tester.pumpWidget(
      _host(
        Center(
          child: SizedBox(
            width: 400,
            child: _row(
              trailing: ZhixinSwipeAction(
                label: '完成',
                icon: FLucideIcons.circleCheck,
                onTriggered: () => triggered++,
              ),
            ),
          ),
        ),
        reduceMotion: true,
      ),
    );
    final resting = tester.getTopLeft(find.text('行内容'));

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('行内容')),
    );
    await gesture.moveBy(const Offset(-160, 0));
    await tester.pump();
    expect(
      tester.getTopLeft(find.text('行内容')).dx,
      lessThan(resting.dx),
      reason: '拖动时行跟着手指走',
    );
    await gesture.up();
    await tester.pump();
    expect(tester.getTopLeft(find.text('行内容')), resting, reason: '一帧就回到原位');
    expect(triggered, 1);
  });

  testWidgets('长按菜单点空白遮罩关闭，不交付任何动作', (tester) async {
    var selected = 0;
    await tester.pumpWidget(
      _host(
        Center(
          child: SizedBox(
            width: 400,
            child: _row(
              actions: [
                ZhixinContextAction(
                  label: '编辑条目',
                  onSelected: () => selected++,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.longPress(find.text('行内容'));
    await tester.pumpAndSettle();
    expect(find.text('编辑条目'), findsOneWidget);
    final action = find
        .ancestor(of: find.text('编辑条目'), matching: find.byType(InkWell))
        .first;
    expect(tester.getSize(action).width, 272);
    expect(tester.getSize(action).height, greaterThanOrEqualTo(44));
    final title = tester.widget<Text>(find.text('预览标题'));
    expect(title.style?.fontWeight, FontWeight.w600);
    expect(title.maxLines, 2);

    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.text('编辑条目'), findsNothing);
    expect(selected, 0);
  });

  testWidgets('减少动态效果时长按菜单直接出现，选定之后照常交付', (tester) async {
    var selected = 0;
    await tester.pumpWidget(
      _host(
        Center(
          child: SizedBox(
            width: 400,
            child: _row(
              actions: [
                ZhixinContextAction(
                  label: '编辑条目',
                  onSelected: () => selected++,
                ),
              ],
            ),
          ),
        ),
        reduceMotion: true,
      ),
    );

    await tester.longPress(find.text('行内容'));
    await tester.pumpAndSettle();
    expect(find.text('编辑条目'), findsOneWidget);

    await tester.tap(find.text('编辑条目'));
    await tester.pumpAndSettle();
    expect(selected, 1);
  });

  testWidgets('矮屏大字下长菜单可滚到最后一项并选中', (tester) async {
    tester.view.physicalSize = const Size(320, 300);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    var selected = 0;
    await tester.pumpWidget(
      _host(
        Center(
          child: _row(
            actions: [
              for (var i = 1; i <= 5; i++)
                ZhixinContextAction(
                  label: '操作 $i',
                  onSelected: () => selected = i,
                ),
            ],
          ),
        ),
      ),
    );
    await tester.longPress(find.text('行内容'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('操作 5'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('操作 5'));
    await tester.pumpAndSettle();
    expect(selected, 5);
    expect(tester.takeException(), isNull);
  });

  testWidgets('菜单的缩放中心跟着长按行在屏幕上的位置走', (tester) async {
    Widget placed({required bool atBottom}) => _host(
      Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: atBottom ? null : 0,
            bottom: atBottom ? 0 : null,
            child: _row(
              actions: [ZhixinContextAction(label: '编辑条目', onSelected: () {})],
            ),
          ),
        ],
      ),
    );

    Alignment scaleAlignment() => tester
        .widget<ScaleTransition>(
          find
              .ancestor(
                of: find.text('编辑条目'),
                matching: find.byType(ScaleTransition),
              )
              .first,
        )
        .alignment;

    // 行贴在屏幕顶部：菜单从上方这一侧展开。
    await tester.pumpWidget(placed(atBottom: false));
    await tester.longPress(find.text('行内容'));
    await tester.pump(const Duration(milliseconds: 40));
    expect(scaleAlignment(), Alignment.topCenter);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();

    // 行贴在屏幕底部：换到下方这一侧展开。
    await tester.pumpWidget(placed(atBottom: true));
    await tester.longPress(find.text('行内容'));
    await tester.pump(const Duration(milliseconds: 40));
    expect(scaleAlignment(), Alignment.bottomCenter);
  });
}

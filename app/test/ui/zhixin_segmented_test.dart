import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';
import 'package:zhixin/ui/design/zhixin_segmented.dart';
import 'package:zhixin/ui/design/zhixin_select.dart';

/// 这一项当前画到的放大倍数。
double _scaleOf(WidgetTester tester, Finder finder) => tester
    .widget<ScaleTransition>(
      find.ancestor(of: finder, matching: find.byType(ScaleTransition)).first,
    )
    .scale
    .value;

void main() {
  testWidgets('窄屏首次显示和外部切换时选中项可见，普通重建保留手动滚动', (tester) async {
    Future<void> show(int selected, double width) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: zhixinTheme,
          home: forui.FTheme(
            data: zhixinForuiTheme,
            child: Scaffold(
              body: SizedBox(
                width: width,
                child: ZhixinSegmented<int>(
                  segments: const [
                    ZhixinSegment(value: 0, label: '最近讨论'),
                    ZhixinSegment(value: 1, label: '学习材料'),
                    ZhixinSegment(value: 2, label: '待复习题目'),
                  ],
                  selected: selected,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(2, 150);
    expect(find.text('待复习题目').hitTestable(), findsOneWidget);
    final last = find.bySemanticsLabel('待复习题目');
    expect(tester.getSemantics(last).rect.height, greaterThanOrEqualTo(44));
    expect(
      tester.getSize(last).height,
      tester.getSize(find.byType(SingleChildScrollView)).height,
    );
    await show(0, 150);
    expect(find.text('最近讨论').hitTestable(), findsOneWidget);
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(-300, 0),
    );
    await tester.pumpAndSettle();
    await show(0, 150);
    expect(find.text('待复习题目').hitTestable(), findsOneWidget);
    await show(2, 580);
    await show(2, 130);
    expect(find.text('待复习题目').hitTestable(), findsOneWidget);
  });

  testWidgets('按下未选中的页签时收缩，选中的一项按下不收缩', (tester) async {
    var selected = '学习记录';
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Center(
                child: ZhixinSegmented<String>(
                  segments: const [
                    ZhixinSegment(value: '学习记录', label: '学习记录'),
                    ZhixinSegment(value: '材料', label: '材料'),
                  ],
                  selected: selected,
                  onChanged: (value) => setState(() => selected = value),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // 按在未选中的一项上时收缩，抬起之后完成切换。
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('材料')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(_scaleOf(tester, find.text('材料')), closeTo(0.95, 0.001));
    expect(_scaleOf(tester, find.text('学习记录')), 1);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected, '材料');

    // 切换之后，选中的一项再按不收缩：它再按一次没有动作。
    final pressed = await tester.startGesture(
      tester.getCenter(find.text('材料')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(_scaleOf(tester, find.text('材料')), 1);
    await pressed.up();
    await tester.pumpAndSettle();

    // 另一项仍然可以按下收缩，并切换回去。
    final back = await tester.startGesture(tester.getCenter(find.text('学习记录')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(_scaleOf(tester, find.text('学习记录')), closeTo(0.95, 0.001));
    await back.up();
    await tester.pumpAndSettle();
    expect(selected, '学习记录');
  });

  testWidgets('放大文字时键盘能滚动到并切换分段，读屏能识别选中项', (tester) async {
    // 1.45 倍放不下三项：这一段要验证的是放不下时的横向滚动与键盘聚焦，
    // 倍数要留出余量，选中项不再套 1px 描边之后 1.3 倍已经刚好排下。
    tester.platformDispatcher.textScaleFactorTestValue = 1.45;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    const firstLabel = '独立完成';
    const lastLabel = '用了应用外帮助';
    var selected = firstLabel;
    final changes = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                child: StatefulBuilder(
                  builder: (context, setState) => ZhixinSegmented<String>(
                    segments: const [
                      ZhixinSegment(value: firstLabel, label: firstLabel),
                      ZhixinSegment(value: '未说明', label: '未说明'),
                      ZhixinSegment(value: lastLabel, label: lastLabel),
                    ],
                    selected: selected,
                    onChanged: (value) {
                      changes.add(value);
                      setState(() => selected = value);
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final first = find.bySemanticsLabel(firstLabel);
    final last = find.bySemanticsLabel(lastLabel);
    expect(
      tester.getSemantics(first),
      isSemantics(
        label: firstLabel,
        isButton: true,
        isInMutuallyExclusiveGroup: true,
        isSelected: true,
        hasTapAction: true,
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(changes, isEmpty);

    final scroll = find.byType(SingleChildScrollView);
    final lastButton = find.ancestor(
      of: find.text(lastLabel),
      matching: find.byType(forui.FFocusedOutline),
    );
    expect(
      tester.getRect(lastButton).right,
      greaterThan(tester.getRect(scroll).right),
    );
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    expect(
      tester.getRect(lastButton).right,
      lessThanOrEqualTo(tester.getRect(scroll).right),
    );
    expect(tester.widget<forui.FFocusedOutline>(lastButton).focused, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(changes, [lastLabel]);
    expect(
      tester.getSemantics(last),
      isSemantics(label: lastLabel, isSelected: true, isFocused: true),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('整条与按钮、输入框同高，按下时轨道与选中底色都不动', (tester) async {
    Future<void> pumpSelected(String value) => tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(20),
              child: ZhixinSegmented<String>(
                segments: const [
                  ZhixinSegment(value: '日程', label: '日程'),
                  ZhixinSegment(value: '事项', label: '事项'),
                  ZhixinSegment(value: '目标', label: '目标'),
                  ZhixinSegment(value: 'AI', label: 'AI'),
                ],
                selected: value,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    await pumpSelected('日程');
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(ZhixinSegmented<String>)).height,
      ZhixinSpace.controlHeight,
    );
    final track = find.ancestor(
      of: find.text('日程'),
      matching: find.byType(ConstrainedBox),
    );
    // 静息态的选中项是一块平底，不带投影与切面，也不启用离屏 BackdropFilter。
    final thumb = find.byKey(const ValueKey('segmented-platter'));
    expect(thumb, findsOneWidget);
    final before = tester.getRect(track.first);
    final thumbBefore = tester.getRect(thumb.first);
    final bounds = tester.getRect(find.byType(ZhixinSegmented<String>));
    expect(thumbBefore.top - bounds.top, 3);
    expect(bounds.bottom - thumbBefore.bottom, 3);
    expect(thumbBefore.center.dy, tester.getCenter(find.text('日程')).dy);

    // 按在未选中的一项上：只有这一项的内容收缩，选中滑块不跟着放大——放大留给
    // 按住选中的那一项，按别的项时它先长大一下像是按错了按钮。
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('目标')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(_scaleOf(tester, find.text('目标')), closeTo(0.95, 0.001));
    expect(tester.getRect(track.first), before);
    expect(
      tester.getRect(thumb.first),
      rectMoreOrLessEquals(thumbBefore, epsilon: 0.01),
    );
    await gesture.up();
    await tester.pumpAndSettle();

    // 按住选中的那一项：滑块与底部四栏同一套物理，一按就浮起（尺寸放大、投影
    // 拉开），位置与整条轨道都不动，也不改用背景采样。
    final held = await tester.startGesture(tester.getCenter(find.text('日程')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    final pressedThumb = tester.getRect(thumb.first);
    expect(pressedThumb.center.dx, closeTo(thumbBefore.center.dx, 0.5));
    expect(pressedThumb.width, greaterThan(thumbBefore.width + 1));
    expect(
      find.descendant(
        of: find.byType(ZhixinSegmented<String>),
        matching: find.byType(AnimatedAlign),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(ZhixinSegmented<String>),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
      reason: '滑块按住与拖动都用算出来的面层，不切换成背景采样',
    );
    await held.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(track.first), before);
    expect(
      tester.getRect(thumb.first),
      rectMoreOrLessEquals(thumbBefore, epsilon: 0.01),
    );
  });

  testWidgets('安排页四个页签在手机宽度下等分整行，选中底色只落在当前项', (tester) async {
    var selected = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: SizedBox(
                width: 342,
                child: StatefulBuilder(
                  builder: (context, setState) => ZhixinSegmented<int>(
                    segments: const [
                      ZhixinSegment(
                        value: 0,
                        label: '日程',
                        icon: FLucideIcons.calendarDays,
                      ),
                      ZhixinSegment(
                        value: 1,
                        label: '事项',
                        icon: FLucideIcons.listChecks,
                      ),
                      ZhixinSegment(
                        value: 2,
                        label: '目标',
                        icon: FLucideIcons.flag,
                      ),
                      ZhixinSegment(
                        value: 3,
                        label: 'AI',
                        icon: FLucideIcons.sparkles,
                      ),
                    ],
                    selected: selected,
                    onChanged: (value) => setState(() => selected = value),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 四个页签等分整行，不退回横向滚动；每一段的宽度相同。
    expect(find.byType(SingleChildScrollView), findsNothing);
    final labels = ['日程', '事项', '目标', 'AI'];
    final widths = [
      for (final label in labels)
        tester.getSize(find.bySemanticsLabel(label)).width,
    ];
    expect(widths.toSet().length, 1, reason: '四个页签应当等宽：$widths');

    // 选中面是一块，中心与当前项的中心对齐；切换之后跟着新的一项。
    // 静息态的选中项是一块平底，不带投影与切面，也不启用离屏 BackdropFilter。
    final thumb = find.byKey(const ValueKey('segmented-platter'));
    expect(thumb, findsOneWidget);
    expect(
      tester.getCenter(thumb).dx,
      closeTo(tester.getCenter(find.bySemanticsLabel('日程')).dx, 0.5),
    );

    // 轨道上下各 3 dp 的间隙也在可点范围内。
    final bounds = tester.getRect(find.byType(ZhixinSegmented<int>));
    for (final label in labels) {
      final segment = find.bySemanticsLabel(label);
      expect(tester.getSemantics(segment).rect.height, bounds.height);
    }
    await tester.tapAt(
      Offset(tester.getCenter(find.text('目标')).dx, bounds.top + 1),
    );
    await tester.pumpAndSettle();
    expect(selected, 2);
    expect(
      tester.getCenter(thumb).dx,
      closeTo(tester.getCenter(find.bySemanticsLabel('目标')).dx, 0.5),
    );
    await tester.tapAt(
      Offset(tester.getCenter(find.text('AI')).dx, bounds.bottom - 1),
    );
    await tester.pumpAndSettle();
    expect(selected, 3);
    expect(
      tester.getCenter(thumb).dx,
      closeTo(tester.getCenter(find.bySemanticsLabel('AI')).dx, 0.5),
    );

    // 横向拖动滑块可以从当前项直接划选到左侧相邻页签。
    final drag = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel('AI')),
    );
    await drag.moveTo(tester.getCenter(find.bySemanticsLabel('事项')));
    await drag.up();
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(
      tester.getCenter(thumb).dx,
      closeTo(tester.getCenter(find.bySemanticsLabel('事项')).dx, 0.5),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('带图标的页签里，图标相对文字下沉一档，两者的墨迹中心对齐', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(20),
              child: ZhixinSegmented<String>(
                segments: const [
                  ZhixinSegment(
                    value: '记录',
                    label: '学习记录',
                    icon: FLucideIcons.history,
                  ),
                  ZhixinSegment(
                    value: '材料',
                    label: '材料',
                    icon: FLucideIcons.bookOpen,
                  ),
                ],
                selected: '记录',
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 外框都居中时，中文的字面重心偏下，图标看上去比文字高。图标单独下沉
    // 一档，这里核对补偿确实加在了图标上，而不是被别处的约束吃掉。
    final icon = tester.getRect(find.byIcon(FLucideIcons.history).first);
    final label = tester.getRect(find.text('学习记录'));
    expect(icon.center.dy, greaterThan(label.center.dy - 2));
    final shift = find.ancestor(
      of: find.byIcon(FLucideIcons.history).first,
      matching: find.byType(Transform),
    );
    expect(shift, findsWidgets);
    final matrix = tester.widget<Transform>(shift.first).transform;
    expect(matrix.getTranslation().y, closeTo(1, 0.01), reason: '图标下沉 1');
    expect(icon.height, 16);
    expect(tester.takeException(), isNull);
  });

  testWidgets('下拉框与输入框同一档高度，按钮矮一档，标签与说明另占高度', (tester) async {
    Future<void> pumpField(Widget child) => tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
            body: Center(child: SizedBox(width: 320, child: child)),
          ),
        ),
      ),
    );
    final select = find.byWidgetPredicate(
      (widget) => widget is forui.FSelect<int>,
    );

    // 不带标签与说明的选择框，框本身与输入框同一档。
    await pumpField(
      forui.FSelect<int>.rich(
        control: .lifted(value: 1, onChange: (_) {}),
        format: (value) => '选项 $value',
        children: const [forui.FSelectItem<int>(value: 1, title: Text('一'))],
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(select).height, ZhixinSpace.fieldHeight);

    await pumpField(
      forui.FTextField(
        control: .managed(controller: TextEditingController()),
        hint: '搜索',
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(forui.FTextField)).height,
      ZhixinSpace.fieldHeight,
    );
    await pumpField(forui.FButton(onPress: () {}, child: const Text('保存')));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(forui.FButton)).height,
      ZhixinSpace.buttonHeight,
      reason: '按钮比控件与输入框都矮一档',
    );

    // 带标签与说明的选择框，两行说明文字落在框外，框本身仍是同一档。
    await pumpField(
      ZhixinSelect<int>(
        value: 1,
        label: '归属目标',
        description: '这一项放在哪个目标下面',
        options: const {1: '概率论期末'},
        onChange: (_) {},
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(select).height, greaterThan(ZhixinSpace.fieldHeight));
    final box = find
        .descendant(of: select, matching: find.byType(EditableText))
        .first;
    expect(
      tester
          .getSize(
            find.ancestor(of: box, matching: find.byType(InputDecorator)).first,
          )
          .height,
      ZhixinSpace.fieldHeight,
    );
  });

  testWidgets('等宽分段拖动时滑块浮起成液态玻璃透镜、支持边缘回弹与文字色连续插值，高对比度下退回实色', (tester) async {
    final selected = ValueNotifier<String>('日程');
    addTearDown(selected.dispose);
    Widget buildHarness({bool highContrast = false}) => MaterialApp(
      theme: zhixinTheme,
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(390, 844),
          highContrast: highContrast,
        ),
        child: forui.FTheme(
          data: zhixinForuiTheme,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 342,
                child: ValueListenableBuilder<String>(
                  valueListenable: selected,
                  builder: (context, current, _) => ZhixinSegmented<String>(
                    segments: const [
                      ZhixinSegment(value: '日程', label: '日程'),
                      ZhixinSegment(value: '目标', label: '目标'),
                      ZhixinSegment(value: '统计', label: '统计'),
                    ],
                    selected: current,
                    onChanged: (next) => selected.value = next,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(buildHarness());
    await tester.pumpAndSettle();

    final colors = tester
        .element(find.byType(ZhixinSegmented<String>))
        .zhixin
        .colors;
    // 静息态的选中项是一块平底，不带投影与切面，也不启用离屏 BackdropFilter。
    final thumb = find.byKey(const ValueKey('segmented-platter'));
    expect(thumb, findsOneWidget);
    final restRect = tester.getRect(thumb);
    expect(tester.widget<Text>(find.text('日程')).style?.color, colors.primary);

    final firstCenter = tester.getCenter(find.text('日程'));
    final secondCenter = tester.getCenter(find.text('目标'));

    // 从第 0 项向左越界拖动，滑块中心越过首项中心呈现橡皮筋阻力，松手回弹回第 0 项。
    final overscrollDrag = await tester.startGesture(firstCenter);
    await tester.pump();
    await overscrollDrag.moveBy(const Offset(-24, 0));
    await overscrollDrag.moveBy(const Offset(-24, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    expect(tester.getCenter(thumb).dx, lessThan(firstCenter.dx));

    final scaleTransform = tester.widget<Transform>(
      find.ancestor(of: thumb, matching: find.byType(Transform)).first,
    );
    expect(scaleTransform.transform.storage[0], greaterThan(1.02));
    expect(scaleTransform.transform.storage[5], greaterThan(1.02));

    await overscrollDrag.up();
    await tester.pumpAndSettle();
    expect(selected.value, '日程');
    expect(tester.getRect(thumb), rectMoreOrLessEquals(restRect, epsilon: 0.5));

    // 拖动到第 0 项与第 1 项正中间：两项文字色随距离连续插值，既不是未选中灰也不是完整主色。
    final midDrag = await tester.startGesture(firstCenter);
    await tester.pump();
    await midDrag.moveBy(const Offset(24, 0));
    await midDrag.moveTo(Offset.lerp(firstCenter, secondCenter, 0.5)!);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    final firstColor = tester.widget<Text>(find.text('日程')).style?.color;
    final secondColor = tester.widget<Text>(find.text('目标')).style?.color;
    expect(firstColor, isNot(colors.onSurfaceVariant));
    expect(firstColor, isNot(colors.primary));
    expect(secondColor, isNot(colors.onSurfaceVariant));
    expect(secondColor, isNot(colors.primary));

    await midDrag.moveTo(secondCenter);
    await tester.pump(const Duration(milliseconds: 32));
    await midDrag.up();
    await tester.pumpAndSettle();
    expect(selected.value, '目标');

    // 高对比度（减少透明度）时拖动回到实色，不渲染 BackdropFilter。
    await tester.pumpWidget(buildHarness(highContrast: true));
    await tester.pumpAndSettle();
    final hcDrag = await tester.startGesture(tester.getCenter(find.text('目标')));
    await tester.pump();
    await hcDrag.moveBy(const Offset(-24, 0));
    await hcDrag.moveTo(tester.getCenter(find.text('日程')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      find.descendant(
        of: find.byType(ZhixinSegmented<String>),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    await hcDrag.up();
    await tester.pumpAndSettle();
    expect(selected.value, '日程');
  });

  testWidgets('等宽分段按住时选中项原地放大，透镜宽高等比扩张且不采样背景', (tester) async {
    final selected = ValueNotifier<String>('日程');
    addTearDown(selected.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: MediaQuery(
          data: const MediaQueryData(size: Size(390, 844)),
          child: forui.FTheme(
            data: zhixinForuiTheme,
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 342,
                  child: ValueListenableBuilder<String>(
                    valueListenable: selected,
                    builder: (context, current, _) => ZhixinSegmented<String>(
                      segments: const [
                        ZhixinSegment(value: '日程', label: '日程'),
                        ZhixinSegment(value: '目标', label: '目标'),
                        ZhixinSegment(value: '统计', label: '统计'),
                      ],
                      selected: current,
                      onChanged: (next) => selected.value = next,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final lens = find.byKey(const ValueKey('segmented-lens'));
    final text = find.text('日程');
    final neighbor = find.text('目标');
    final restLens = tester.getRect(lens);
    final restText = tester.getRect(text);
    final restNeighbor = tester.getRect(neighbor);
    expect(find.byType(BackdropFilter), findsNothing);

    final gesture = await tester.startGesture(tester.getCenter(text));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final lifted = tester.getRect(lens);
    expect(
      lifted.width / restLens.width,
      closeTo(1 + ZhixinGlassLens.segmentGrow.x, 0.01),
    );
    expect(
      lifted.height / restLens.height,
      closeTo(1 + ZhixinGlassLens.segmentGrow.y, 0.01),
    );
    expect(
      lifted.width / restLens.width,
      closeTo(lifted.height / restLens.height, 0.005),
      reason: '透镜宽高按同一比例放大',
    );
    final enlarged = tester.getRect(text);
    expect(
      enlarged.center,
      offsetMoreOrLessEquals(restText.center, epsilon: 0.05),
      reason: '页签围绕自身中心放大，位置不动',
    );
    expect(
      enlarged.width / restText.width,
      closeTo(ZhixinGlassLens.segmentMagnification, 0.03),
    );
    expect(
      tester.getRect(neighbor).center,
      offsetMoreOrLessEquals(restNeighbor.center, epsilon: 0.05),
      reason: '邻近页签不跟着移动',
    );
    expect(find.byType(BackdropFilter), findsNothing, reason: '透镜不再用背景采样放大');

    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(lens), rectMoreOrLessEquals(restLens, epsilon: 0.01));
    expect(tester.getRect(text), rectMoreOrLessEquals(restText, epsilon: 0.01));
  });

  testWidgets('分段控件减少动态效果时跳过容器与颜色动画构建器', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(150, 400),
            disableAnimations: true,
          ),
          child: forui.FTheme(
            data: zhixinForuiTheme,
            child: Scaffold(
              body: SizedBox(
                width: 150,
                child: ZhixinSegmented<int>(
                  segments: const [
                    ZhixinSegment(value: 0, label: '最近讨论'),
                    ZhixinSegment(value: 1, label: '学习材料'),
                    ZhixinSegment(value: 2, label: '待复习题目'),
                  ],
                  selected: 0,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(ZhixinSegmented<int>),
        matching: find.byType(AnimatedContainer),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(ZhixinSegmented<int>),
        matching: find.byWidgetPredicate(
          (w) => w is TweenAnimationBuilder<Color?>,
        ),
      ),
      findsNothing,
    );
  });
}

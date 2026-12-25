import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';

const _capsuleChildKey = ValueKey('slot-capsule-child');

/// 选中滑块的宿主：控制器的 vsync 与读方向的上下文都要真的挂在树上，
/// 胶囊与控制器共用同一个实例。
class _SliderHarness extends StatefulWidget {
  const _SliderHarness({
    super.key,
    required this.count,
    required this.initialIndex,
    this.onChanged,
  });

  final int count;
  final int initialIndex;
  final ValueChanged<int>? onChanged;

  @override
  State<_SliderHarness> createState() => _SliderHarnessState();
}

class _SliderHarnessState extends State<_SliderHarness>
    with TickerProviderStateMixin {
  late int index;
  late final ZhixinSlotSliderController slider;

  @override
  void initState() {
    super.initState();
    index = widget.initialIndex;
    slider = ZhixinSlotSliderController(
      vsync: this,
      initialIndex: widget.initialIndex,
      countProvider: () => widget.count,
      indexProvider: () => index,
      contextProvider: () => context,
      onChange: (next) {
        index = next;
        widget.onChanged?.call(next);
      },
    );
  }

  @override
  void dispose() {
    slider.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 300,
    height: 40,
    child: ZhixinSlotCapsule(
      slider: slider,
      trackWidth: 300,
      count: widget.count,
      grow: ZhixinGlassLens.segmentGrow,
      child: const SizedBox.expand(key: _capsuleChildKey),
    ),
  );
}

/// 选中胶囊的滑块：拖动取消后的回位、位置越过上限时的收束、从右往左排版下
/// 的方向换算，以及胶囊在轨道坐标里的位置。
///
/// 这些分支在意的是横向拖动与索引之间的换算，直接驱动控制器比透过页签或底栏
/// 更稳：速度与取消时机都能给准。
void main() {
  _SliderHarnessState stateOf(WidgetTester tester) =>
      tester.state<_SliderHarnessState>(find.byType(_SliderHarness));

  Future<_SliderHarnessState> pumpHarness(
    WidgetTester tester, {
    required int count,
    int initialIndex = 0,
    bool rtl = false,
    ValueChanged<int>? onChanged,
  }) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        child: _SliderHarness(
          count: count,
          initialIndex: initialIndex,
          onChanged: onChanged,
        ),
      ),
    );
    return stateOf(tester);
  }

  /// 从轨道右侧按下：本地坐标落在最后一档的右缘，抓握偏移吃掉这半格，
  /// 胶囊先不跳。
  DragStartDetails pressAtRightEdge() =>
      DragStartDetails(localPosition: const Offset(200, 20));

  testWidgets('拖动取消时胶囊回到当前项，浮起落回', (tester) async {
    final state = await pumpHarness(tester, count: 3);
    final slider = state.slider;

    slider.handleDragStart(pressAtRightEdge(), 300);
    expect(slider.dragging, isTrue);

    slider.handleDragUpdate(
      DragUpdateDetails(
        globalPosition: const Offset(250, 20),
        localPosition: const Offset(250, 20),
        delta: const Offset(150, 0),
        primaryDelta: 150,
      ),
      300,
    );
    expect(
      slider.position.value,
      greaterThan(1.0),
      reason: '手指甩到最后一档之外时胶囊跟着越界',
    );
    expect(slider.stretch, isNot(0), reason: '拖动中按移动方向横向拉伸');

    slider.handleDragCancel();
    expect(slider.dragging, isFalse);
    expect(slider.stretch, 0);

    await tester.pumpAndSettle();
    expect(
      slider.position.value,
      closeTo(0, 0.001),
      reason: '取消之后回到调用方手里的当前项，不停在越界位置',
    );
    expect(slider.liftProgress, 0, reason: '松手后浮起落回');
  });

  testWidgets('位置越过上限时同步索引把它收在最后一档', (tester) async {
    final changed = <int>[];
    final state = await pumpHarness(tester, count: 2, onChanged: changed.add);
    final slider = state.slider;

    slider.handleDragStart(pressAtRightEdge(), 200);
    slider.handleDragUpdate(
      DragUpdateDetails(
        globalPosition: const Offset(200, 20),
        localPosition: const Offset(200, 20),
        delta: const Offset(200, 0),
        primaryDelta: 200,
      ),
      200,
    );
    expect(slider.position.value, greaterThan(1.0));

    // 拖动期间页面同步一次索引：越界的那一点要收回上限。
    slider.syncIndex(1, 1);
    expect(slider.position.value, closeTo(1, 0.001));

    slider.handleDragEnd(DragEndDetails(), 200);
    await tester.pumpAndSettle();
    expect(changed, [1]);
    expect(slider.position.value, closeTo(1, 0.001));
  });

  testWidgets('从右往左排版时左端是最后一档，向左甩跨到下一档', (tester) async {
    final changed = <int>[];
    final state = await pumpHarness(
      tester,
      count: 2,
      rtl: true,
      onChanged: changed.add,
    );
    final slider = state.slider;

    slider.handleDragStart(pressAtRightEdge(), 200);
    expect(slider.dragging, isTrue);

    // 从右往左时，下一档在左边：手指向左甩，速度按反方向折算成正的位移。
    slider.handleDragEnd(
      DragEndDetails(
        velocity: const Velocity(pixelsPerSecond: Offset(-800, 0)),
        primaryVelocity: -800,
      ),
      200,
    );
    await tester.pumpAndSettle();

    expect(changed, [1], reason: '向左甩跨到最后一档');
  });

  testWidgets('胶囊在轨道右侧一边，位置对得上档位', (tester) async {
    final state = await pumpHarness(tester, count: 3);

    final ltr = tester.getRect(find.byKey(_capsuleChildKey));
    expect(ltr.left, closeTo(0, 0.001), reason: '从左往右时第一档贴着左缘');
    expect(ltr.width, closeTo(100, 0.001));

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.rtl,
        child: _SliderHarness(
          key: const ValueKey('rtl'),
          count: 3,
          initialIndex: state.index,
        ),
      ),
    );
    final rtlState = stateOf(tester);
    final rect = ZhixinGlassLens.rect(
      slider: rtlState.slider,
      trackWidth: 300,
      trackHeight: 40,
      count: 3,
      grow: ZhixinGlassLens.segmentGrow,
      rtl: true,
    );
    expect(rect.left, closeTo(200, 0.001), reason: '从右往左时第一档贴着右缘，胶囊矩形整体左移一格');
    expect(rect.width, closeTo(100, 0.001));
    expect(rect.center.dy, closeTo(20, 0.001));

    final rtlCapsule = tester.getRect(find.byKey(_capsuleChildKey));
    expect(rtlCapsule.left, closeTo(200, 0.001));
    expect(rtlCapsule.right, closeTo(300, 0.001));
  });

  testWidgets('合并监听复用同一实例，目标变化未触发位移时高亮仍精确', (tester) async {
    final state = await pumpHarness(tester, count: 3, initialIndex: 0);
    final slider = state.slider;
    expect(identical(slider.listenable, slider.listenable), isTrue);

    slider.handleTap(2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 24));
    expect(slider.focusOf(1), 0.0, reason: '跨过中间槽位时不额外点亮');

    slider.handleTap(1);
    expect(
      slider.focusOf(1),
      greaterThan(0.0),
      reason: '目标切换后未触发位移回调时立即返回新目标高亮',
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(slider.focusOf(1), closeTo(1.0, 0.001));
  });
}

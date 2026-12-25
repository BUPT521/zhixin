import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_glass.dart';
import 'zhixin_toast.dart';

/// 悬浮液态玻璃底栏的一项。
class ZhixinBottomBarItem {
  const ZhixinBottomBarItem({required this.icon, required this.label});

  final IconData icon;
  final String label;
}

/// iOS 26 风格的悬浮液态玻璃底栏。
///
/// 胶囊与右侧独立的圆形新建按钮悬浮在底部安全区上方，通过 [BackdropFilter.grouped] 采样背后滚动的内容，
/// 叠加多层半透明高光底色、纯净外投影与切面渐变高光描边；选中态以一块可拖动
/// 的液态玻璃胶囊指示，点按时快速到位再缩回，手指在底栏上横向滑动时胶囊实时
/// 浮起并连续跟手移动，拖过边界带橡皮筋阻尼，松手按位置与速度选择目标。
/// 传入 [onCreate] 时，右侧另有一枚略小的圆形玻璃加号按钮。
///
/// 系统开启“减少动态效果”或“高对比度”时自动退回不透明实色表面与清晰描边，
/// 动画时长归零。
class ZhixinBottomBar extends StatefulWidget {
  const ZhixinBottomBar({
    super.key,
    required this.index,
    required this.items,
    required this.onChange,
    this.onCreate,
  }) : assert(items.length > 0);

  /// 悬浮底栏在内容区底部预留的视觉高度（不含系统底部安全区），注入下层
  /// [MediaQuery.padding.bottom] 后，列表末项可完整滚出胶囊上方，同时滚动时
  /// 内容会从半透明胶囊背后穿过。
  static const double clearance = 79.0;

  /// 按当前文本缩放计算底栏所需预留高度：常规字号维持 [clearance]，超大字号下
  /// 顺延文字增高部分，防止列表末行被放大后的底栏遮挡。
  static double clearanceFor(BuildContext context) {
    final scaled = MediaQuery.textScalerOf(context).scale(11.0) * 1.45;
    final extra = (scaled - 16.0).clamp(0.0, double.infinity);
    return clearance + extra;
  }

  /// 胶囊净高下限；大字号下按内容自然增高，避免窄屏放大字体时溢出。
  static const double _barMinHeight = 56.0;

  /// 大屏与横屏下胶囊与加号整组的最大宽度，避免胶囊被拉成过长的横条。
  static const double _maxWidth = 420.0;

  /// 胶囊左右离屏边的呼吸边距。
  static const double _horizontalMargin = 16.0;

  /// 无底部安全区时的悬空距离。
  static const double _bottomMarginNoInset = 16.0;

  /// 有系统底部安全区（手势条）时在安全区之上的悬空距离。
  static const double _bottomMarginWithInset = 12.0;

  /// 胶囊外框与内部可滑动玻璃块之间的内边距。
  static const double _innerPadding = 4.0;

  /// 图标尺寸。
  static const double _iconSize = 21.0;

  /// 右侧独立圆形新建按钮的直径与图标尺寸：比底栏净高略小一档，视觉上更轻。
  static const double _actionSize = 54.0;
  static const double _actionIconSize = 23.0;

  /// 胶囊与新建按钮之间的间隙。
  static const double _actionGap = 14.0;

  final int index;
  final List<ZhixinBottomBarItem> items;
  final ValueChanged<int> onChange;

  /// 右侧圆形加号的动作；为空时不显示这枚按钮。
  final VoidCallback? onCreate;

  @override
  State<ZhixinBottomBar> createState() => _ZhixinBottomBarState();
}

class _ZhixinBottomBarState extends State<ZhixinBottomBar>
    with TickerProviderStateMixin {
  late final ZhixinSlotSliderController _slider = ZhixinSlotSliderController(
    vsync: this,
    initialIndex: widget.index,
    countProvider: () => widget.items.length,
    indexProvider: () => widget.index,
    contextProvider: () => context,
    onChange: (next) => widget.onChange(next),
  );

  _LensCutout? _lensCutout;
  int? _lensCutoutCount;
  bool? _lensCutoutRtl;

  _LensCutout _cutoutFor(int count, bool rtl) {
    final existing = _lensCutout;
    if (existing != null &&
        _lensCutoutCount == count &&
        _lensCutoutRtl == rtl) {
      return existing;
    }
    final created = _LensCutout(slider: _slider, count: count, rtl: rtl);
    _lensCutout = created;
    _lensCutoutCount = count;
    _lensCutoutRtl = rtl;
    return created;
  }

  /// 底座上的触摸辉光：按到哪里从哪里亮起，拖动时跟着手指走。
  late final ZhixinGlassGlowController _glow = ZhixinGlassGlowController(
    vsync: this,
  );

  /// 指针在轨道里的位置换算到底座（多一圈内边距）的坐标。
  static const Offset _trackOrigin = Offset(
    ZhixinBottomBar._innerPadding,
    ZhixinBottomBar._innerPadding,
  );

  @override
  void didUpdateWidget(covariant ZhixinBottomBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _slider.syncIndex(widget.index, oldWidget.index);
  }

  @override
  void dispose() {
    _slider.dispose();
    _glow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = context.isLight;
    final reduceTransparency = context.reduceTransparency;
    // 避让按 viewPadding 算：padding 等于 viewPadding 减 viewInsets，键盘弹起时
    // 归零，用它会让底栏跟着键盘动画往下沉一截、收起时再升回来；viewPadding 是
    // 系统的稳定安全区，键盘起落的过程里不变，底栏因此停在原处，只被键盘盖住。
    final safe = MediaQuery.viewPaddingOf(context);
    final bottomGap = safe.bottom > 0
        ? safe.bottom + ZhixinBottomBar._bottomMarginWithInset
        : ZhixinBottomBar._bottomMarginNoInset;

    final track = Padding(
      padding: const EdgeInsets.all(ZhixinBottomBar._innerPadding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final trackWidth = constraints.maxWidth;
          return Listener(
            behavior: HitTestBehavior.translucent,
            // 按住选中的那一栏才抬起胶囊：按别的栏时把选中的胶囊放大，看起来像
            // 按错了按钮。
            // 按任何一栏玻璃都会从指尖亮起；透镜只在按住选中那一栏时浮起。
            onPointerDown: (event) {
              _slider.pressAt(event.localPosition, trackWidth);
              _glow.down(
                event.localPosition + _trackOrigin,
                reduceMotion: context.reduceMotion,
              );
            },
            onPointerMove: (event) =>
                _glow.move(event.localPosition + _trackOrigin),
            onPointerUp: (_) {
              _slider.press(false);
              _glow.up();
            },
            onPointerCancel: (_) {
              _slider.press(false);
              _glow.up();
            },
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragStart: (d) =>
                  _slider.handleDragStart(d, trackWidth),
              onHorizontalDragUpdate: (d) =>
                  _slider.handleDragUpdate(d, trackWidth),
              onHorizontalDragEnd: (d) => _slider.handleDragEnd(d, trackWidth),
              onHorizontalDragCancel: _slider.handleDragCancel,
              child: _buildTrackContent(
                context,
                theme: theme,
                light: light,
                reduceTransparency: reduceTransparency,
                trackWidth: trackWidth,
              ),
            ),
          );
        },
      ),
    );

    // 透镜画在胶囊与右侧加号之后：它是一块盖在两者之上的玻璃，底座自己的边框
    // 与高光不会出现在透镜里，按住最右一栏时越出胶囊右缘的那一段也压在加号与
    // 它的投影上面，不会被切掉。选中项的放大由槽位自己围绕图标与文字各自的中
    // 心完成，不移动两者的位置；透镜本身等比放大。
    final lens = reduceTransparency
        ? null
        : IgnorePointer(
            child: RepaintBoundary(
              child: Padding(
                padding: const EdgeInsets.all(ZhixinBottomBar._innerPadding),
                child: LayoutBuilder(
                  builder: (context, constraints) => Stack(
                    clipBehavior: Clip.none,
                    children: [
                      ZhixinSlotCapsule(
                        slider: _slider,
                        trackWidth: constraints.maxWidth,
                        count: widget.items.length,
                        grow: ZhixinGlassLens.barGrow,
                        child: CustomPaint(
                          key: const ValueKey('bottom-bar-lens'),
                          painter: ZhixinLensPainter(
                            lift: _slider.lift,
                            light: light,
                            borderRadius: kCapsuleRadius,
                            textDirection: Directionality.of(context),
                            pixelRatio: MediaQuery.devicePixelRatioOf(context),
                            solidBorderColor: theme.colors.outlineVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );

    // 底栏比 48 高的控件高一截，圆角取任意高度的胶囊档，两侧才不会各留一段
    // 直边。透镜不在玻璃里绘制，玻璃只按它的轮廓让出投影与切面被盖住的一块。
    final bar = Flexible(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ZhixinBottomBar._barMinHeight,
        ),
        child: RepaintBoundary(
          child: ZhixinLiquidGlass(
            key: const ValueKey('bottom-bar-glass'),
            borderRadius: kCapsuleRadius,
            glow: reduceTransparency ? null : _glow,
            foregroundCutout: lens == null
                ? null
                : _cutoutFor(
                    widget.items.length,
                    Directionality.of(context) == TextDirection.rtl,
                  ),
            child: track,
          ),
        ),
      ),
    );
    final onCreate = widget.onCreate;

    return ZhixinToastClearance(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          safe.left + ZhixinBottomBar._horizontalMargin,
          0,
          safe.right + ZhixinBottomBar._horizontalMargin,
          bottomGap,
        ),
        child: Center(
          heightFactor: 1.0,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ZhixinBottomBar._maxWidth,
            ),
            child: Stack(
              key: const ValueKey('bottom-bar-group'),
              clipBehavior: Clip.none,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    bar,
                    if (onCreate != null) ...[
                      const SizedBox(width: ZhixinBottomBar._actionGap),
                      ZhixinNavCreateButton(onPressed: onCreate),
                    ],
                  ],
                ),
                // 透镜这一层与胶囊同框：它从胶囊左缘铺到加号左缘，正好是底栏
                // 玻璃的位置，排在上面的那一行之后绘制。
                if (lens != null)
                  PositionedDirectional(
                    start: 0,
                    end: onCreate == null
                        ? 0
                        : ZhixinBottomBar._actionGap +
                              ZhixinBottomBar._actionSize,
                    top: 0,
                    bottom: 0,
                    child: lens,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTrackContent(
    BuildContext context, {
    required ZhixinTheme theme,
    required bool light,
    required bool reduceTransparency,
    required double trackWidth,
  }) {
    final count = widget.items.length;

    return RepaintBoundary(
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 选中胶囊的平底：画在图标下面，静息时只有这一块纯色；按住、拖动与点别的栏
          // 切换时淡出，换成底座外面那层透镜。
          Positioned.fill(
            child: IgnorePointer(
              child: ZhixinSlotCapsule(
                slider: _slider,
                trackWidth: trackWidth,
                count: count,
                grow: ZhixinGlassLens.barGrow,
                child: reduceTransparency
                    ? DecoratedBox(
                        key: const ValueKey('bottom-bar-platter'),
                        decoration: ShapeDecoration(
                          // 选中块的底色取中性表面，主题色只出现在图标与文字上。
                          color: light
                              ? theme.colors.surfaceContainerHigh
                              : theme.colors.surfaceSelected,
                          shape: RoundedSuperellipseBorder(
                            borderRadius: kCapsuleRadius,
                            side: BorderSide(
                              color: theme.colors.outlineVariant,
                              width: 0.75,
                            ),
                          ),
                        ),
                      )
                    : CustomPaint(
                        key: const ValueKey('bottom-bar-platter'),
                        painter: ZhixinLensPlatterPainter(
                          lift: _slider.lift,
                          color: ZhixinGlassLens.platterOnGlass(theme),
                          borderRadius: kCapsuleRadius,
                          textDirection: Directionality.of(context),
                        ),
                      ),
              ),
            ),
          ),
          // 四栏图标与标签：拖动时随胶囊实时过渡；点按或程序跨栏切换只过渡起止两栏，
          // 中间经过的槽位保持未选中色与静息态。
          // 四栏撑满底座的内框：平底与底座外那层透镜都按这块内框定位，两者一样大。
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight:
                  ZhixinBottomBar._barMinHeight -
                  2 * ZhixinBottomBar._innerPadding,
            ),
            child: Row(
              children: [
                for (final (i, item) in widget.items.indexed)
                  Expanded(
                    child: _BottomBarSlot(
                      index: i,
                      item: item,
                      selected: i == widget.index,
                      listenable: _slider.listenable,
                      lift: _slider.lift,
                      focusOf: _slider.focusOf,
                      activeColor: theme.colors.primary,
                      inactiveColor: theme.colors.onSurfaceVariant,
                      onTap: () => _slider.handleTap(i),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 底栏右侧独立的圆形新建按钮：与底栏同高的玻璃圆片，中间一个加号。
///
/// 按下时与顶栏圆形玻璃按钮一样鼓起并从指尖亮起；系统减少透明度或高对比度时
/// 随 [ZhixinLiquidGlass] 退回实色圆片。
class ZhixinNavCreateButton extends StatelessWidget {
  const ZhixinNavCreateButton({
    super.key,
    required this.onPressed,
    this.hitKey = const ValueKey('bottom-bar-create'),
  });

  final VoidCallback onPressed;
  final Key hitKey;

  @override
  Widget build(BuildContext context) {
    final colors = context.zhixin.colors;
    return Semantics(
      button: true,
      label: '新建',
      child: Tooltip(
        message: '新建',
        child: PressFeedback.glass(
          child: GestureDetector(
            key: hitKey,
            behavior: HitTestBehavior.opaque,
            onTap: onPressed,
            child: ZhixinLiquidGlass(
              borderRadius: kCapsuleRadius,
              subtleShadow: true,
              interactive: true,
              child: SizedBox(
                width: ZhixinBottomBar._actionSize,
                height: ZhixinBottomBar._actionSize,
                child: Center(
                  child: Icon(
                    FLucideIcons.plus,
                    size: ZhixinBottomBar._actionIconSize,
                    color: colors.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 玻璃在透镜覆盖处让出的一整块：外投影与切面只画在透镜轮廓之外。
///
/// 透镜盖在底座上面，底座自己的投影与切面若画进透镜范围，会从透镜的半透明
/// 面里透出来成为第二道边；所以按透镜当前的位置与尺寸逐帧裁掉被盖住的部分。
/// 透镜静息时底座整块照常绘制。
class _LensCutoutNotifier extends ChangeNotifier {
  _LensCutoutNotifier(this.slider);

  final ZhixinSlotSliderController slider;
  bool _wasLifted = false;

  void _onPosition() {
    if (slider.liftProgress > 0.01) {
      notifyListeners();
    }
  }

  void _onLift() {
    final lifted = slider.liftProgress > 0.01;
    if (lifted || _wasLifted) {
      _wasLifted = lifted;
      notifyListeners();
    }
  }

  @override
  void addListener(VoidCallback listener) {
    final wasEmpty = !hasListeners;
    super.addListener(listener);
    if (wasEmpty && hasListeners) {
      _wasLifted = slider.liftProgress > 0.01;
      slider.position.addListener(_onPosition);
      slider.lift.addListener(_onLift);
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    final hadListeners = hasListeners;
    super.removeListener(listener);
    if (hadListeners && !hasListeners) {
      slider.position.removeListener(_onPosition);
      slider.lift.removeListener(_onLift);
    }
  }
}

class _LensCutout extends CustomClipper<Path> {
  _LensCutout({required this.slider, required this.count, required this.rtl})
    : _reclip = _LensCutoutNotifier(slider);

  static final Path _fullPath = Path()..addRect(Rect.largest);

  final ZhixinSlotSliderController slider;
  final int count;
  final bool rtl;
  final _LensCutoutNotifier _reclip;

  Size? _lastSize;
  Rect? _lastRect;
  Path? _lastPath;

  @override
  void addListener(VoidCallback listener) => _reclip.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _reclip.removeListener(listener);

  @override
  Path getClip(Size size) {
    if (slider.liftProgress <= 0.01) return _fullPath;
    const inset = ZhixinBottomBar._innerPadding;
    final trackWidth = size.width - 2 * inset;
    final trackHeight = size.height - 2 * inset;
    if (trackWidth <= 0 || trackHeight <= 0) return _fullPath;
    // 外扩半个轮廓宽度：底座切面与透镜轮廓相交处留一点余量，裁边的抗锯齿
    // 不会在透镜里留下底座的深色碎点。
    final rect = ZhixinGlassLens.rect(
      slider: slider,
      trackWidth: trackWidth,
      trackHeight: trackHeight,
      count: count,
      grow: ZhixinGlassLens.barGrow,
      rtl: rtl,
    ).shift(const Offset(inset, inset)).inflate(1.0);
    if (rect.isEmpty) return _fullPath;
    if (_lastSize == size && _lastRect == rect && _lastPath != null) {
      return _lastPath!;
    }
    final direction = rtl ? TextDirection.rtl : TextDirection.ltr;
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Rect.largest)
      ..addRSuperellipse(
        kCapsuleRadius.resolve(direction).toRSuperellipse(rect),
      );
    _lastSize = size;
    _lastRect = rect;
    _lastPath = path;
    return path;
  }

  @override
  bool shouldReclip(covariant _LensCutout oldClipper) =>
      oldClipper.slider != slider ||
      oldClipper.count != count ||
      oldClipper.rtl != rtl;
}

/// 单个底栏槽位：支持点击、语义播报，以及随液态胶囊靠近
/// 时的连续色值插值。
class _BottomBarSlot extends StatefulWidget {
  const _BottomBarSlot({
    required this.index,
    required this.item,
    required this.selected,
    required this.listenable,
    required this.lift,
    required this.focusOf,
    required this.activeColor,
    required this.inactiveColor,
    required this.onTap,
  });

  final int index;
  final ZhixinBottomBarItem item;
  final bool selected;
  final Listenable listenable;
  final Animation<double> lift;
  final double Function(int index) focusOf;
  final Color activeColor;
  final Color inactiveColor;
  final VoidCallback onTap;

  @override
  State<_BottomBarSlot> createState() => _BottomBarSlotState();
}

class _BottomBarSlotState extends State<_BottomBarSlot> {
  bool _focused = false;
  bool _focusHighlight = false;
  late double _scale;
  late Color _color;

  ({double scale, Color color}) _computeVisuals() {
    final focus = widget.focusOf(widget.index);
    // 放大围绕图标与文字各自的中心，位置始终与静息时相同；不采样背景，底座的边框
    // 与高光不会被卷进透镜里。
    final scale =
        1 + (ZhixinGlassLens.barMagnification - 1) * widget.lift.value * focus;
    final color =
        Color.lerp(widget.inactiveColor, widget.activeColor, focus) ??
        widget.inactiveColor;
    return (scale: scale, color: color);
  }

  void _onSliderChanged() {
    final next = _computeVisuals();
    if (next.scale == _scale && next.color == _color) return;
    setState(() {
      _scale = next.scale;
      _color = next.color;
    });
  }

  @override
  void initState() {
    super.initState();
    final initial = _computeVisuals();
    _scale = initial.scale;
    _color = initial.color;
    widget.listenable.addListener(_onSliderChanged);
  }

  @override
  void didUpdateWidget(covariant _BottomBarSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable.removeListener(_onSliderChanged);
      widget.listenable.addListener(_onSliderChanged);
    }
    final next = _computeVisuals();
    _scale = next.scale;
    _color = next.color;
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_onSliderChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    // 固定强调字重：选中与未选中只插值颜色，避免切换瞬间字宽跳变引起重排。
    final baseLabelStyle = theme.text.labelSmall.copyWith(
      fontWeight: FontWeight.w600,
    );

    return Semantics(
      button: true,
      selected: widget.selected,
      inMutuallyExclusiveGroup: true,
      label: widget.item.label,
      focusable: true,
      focused: _focused,
      excludeSemantics: true,
      onTap: widget.onTap,
      child: FocusableActionDetector(
        includeFocusSemantics: false,
        mouseCursor: SystemMouseCursors.click,
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onShowFocusHighlight: (show) {
          if (_focusHighlight != show) setState(() => _focusHighlight = show);
        },
        child: forui.FFocusedOutline(
          focused: _focusHighlight,
          style: forui.FFocusedOutlineStyle(
            color: theme.colors.onSurface,
            borderRadius: kCapsuleRadius,
            width: 2,
            spacing: -2,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            // 按下不铺底色：底栏只保留选中胶囊随手指浮起这一种反馈；放大写在
            // 图标与文字各自的 Transform 上，围绕自身中心，不会挪动布局位置。
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              // 仅在自身缩放或颜色变化时重建图标与文字，跨栏动画途中未受影响的槽位
              // 不触发重排与重建。
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    height: ZhixinBottomBar._iconSize,
                    child: Transform.scale(
                      scale: _scale,
                      child: Icon(
                        widget.item.icon,
                        size: ZhixinBottomBar._iconSize,
                        color: _color,
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Transform.scale(
                    scale: _scale,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        widget.item.label,
                        maxLines: 1,
                        softWrap: false,
                        style: baseLabelStyle.copyWith(color: _color),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

part of 'zhixin_glass.dart';

// 等宽液态滑块的槽位、跟手拖拽与落位物理引擎。

/// 等宽液态滑块物理引擎，由悬浮底栏与页内分段控件共用。
///
/// 管理连续槽位坐标（含临界阻尼弹簧落位与松手速度延续）、浮起进度、横向速度
/// 拉伸因子与边缘橡皮筋阻尼。
///
/// 浮起进度 [lift] 由一枚带过冲的弹簧驱动（[ZhixinMotion.lensSpringDescription]），
/// 数值会短暂越过 1 或落到 0 以下：按住时透镜放大过头一点再回来，松手时略缩一点
/// 再落定。透明度这类量取 [liftProgress]（夹在 0 到 1），尺寸取原值。
///
/// 浮起有三种来源：按住当前项、横向拖动、点别的项切换。最后一种是“行进中的透镜”：
/// 胶囊离开原位时浮起，快到目标时落回平底，与 iOS 26 的底栏一致；程序切换（页面
/// 左右滑动带动的同步）不浮起。
class ZhixinSlotSliderController {
  ZhixinSlotSliderController({
    required TickerProvider vsync,
    required int initialIndex,
    required this.countProvider,
    required this.indexProvider,
    required this.contextProvider,
    required this.onChange,
    this.overscrollLimit = 0.18,
    this.maxOverscrollPx,
    this.flingVelocity = 260.0,
    this.onDragStateChanged,
  }) : _position = AnimationController.unbounded(
         vsync: vsync,
         value: initialIndex.toDouble(),
       ),
       _lift = AnimationController.unbounded(vsync: vsync, value: 0.0),
       _lastHapticSlot = initialIndex,
       _targetSlot = initialIndex {
    _position.addListener(_onPositionChanged);
  }

  final int Function() countProvider;
  final int Function() indexProvider;
  final BuildContext Function() contextProvider;
  final ValueChanged<int> onChange;
  final VoidCallback? onDragStateChanged;

  final double overscrollLimit;
  final double? maxOverscrollPx;
  final double flingVelocity;

  final AnimationController _position;
  final AnimationController _lift;

  double _stretch = 0.0;
  bool _dragging = false;
  int _dragStartSlot = 0;
  double _grabOffset = 0.0;
  int _lastHapticSlot = 0;
  int _targetSlot;
  List<double> _lastFocus = const [];
  List<double> _focusCaps = const [];
  double? _animatingTarget;
  bool _disposed = false;

  /// 手指正按在当前项上。
  bool _pressed = false;

  /// 点按切换的透镜正在行进：快到目标时落回平底。
  bool _transit = false;

  /// 行进中的透镜浮到的高度：比按住低一档，跨一格时弹簧还没升满就开始落。
  static const double _transitLift = 0.8;

  /// 胶囊离目标还剩多少格时落回平底。
  static const double _transitLandDistance = 0.3;

  Animation<double> get position => _position;

  /// 浮起进度的原值，带弹簧过冲，可能略大于 1 或略小于 0。
  Animation<double> get lift => _lift;

  /// 夹在 0 到 1 之间的浮起进度，给透明度与颜色用。
  double get liftProgress => _lift.value.clamp(0.0, 1.0);
  double get stretch => _stretch;
  bool get dragging => _dragging;

  static double _proximityFocus(int slot, double pos) {
    final distance = (pos - slot).abs().clamp(0.0, 1.0);
    return 1.0 - Curves.easeOut.transform(distance);
  }

  void _ensureSlotState(int count) {
    if (_lastFocus.length == count) return;
    final pos = _position.value;
    _lastFocus = [for (var i = 0; i < count; i++) _proximityFocus(i, pos)];
    _focusCaps = List<double>.of(_lastFocus);
  }

  void _onPositionChanged() {
    final count = countProvider();
    _ensureSlotState(count);
    final pos = _position.value;
    if (_transit &&
        !_dragging &&
        (pos - _targetSlot).abs() <= _transitLandDistance) {
      _transit = false;
      if (!_pressed) _setLift(false);
    }
    if (_dragging) {
      for (var i = 0; i < count; i++) {
        final focus = _proximityFocus(i, pos);
        _lastFocus[i] = focus;
        _focusCaps[i] = focus;
      }
      return;
    }
    for (var i = 0; i < count; i++) {
      final raw = _proximityFocus(i, pos);
      final focus = i == _targetSlot ? raw : math.min(raw, _focusCaps[i]);
      _lastFocus[i] = focus;
      if (i != _targetSlot) {
        _focusCaps[i] = focus;
      }
    }
  }

  void _setTransitionTarget(int target) {
    final count = countProvider();
    _ensureSlotState(count);
    _targetSlot = target;
    for (var i = 0; i < count; i++) {
      _focusCaps[i] = _lastFocus[i];
    }
  }

  /// 当前槽位的高亮进度 `[0, 1]`。
  ///
  /// 拖动期间各槽位随胶囊实时插值；非拖动切栏时只让目标槽位随胶囊靠近渐亮，
  /// 其余槽位至多从离开时已有的高亮渐暗，跨过中间槽位时不额外点亮。
  double focusOf(int index) {
    final count = countProvider();
    _ensureSlotState(count);
    if (index < 0 || index >= count) return 0.0;
    final raw = _proximityFocus(index, _position.value);
    if (_dragging || index == _targetSlot) return raw;
    return math.min(raw, _focusCaps[index]);
  }

  void syncIndex(int newIndex, int oldIndex) {
    final maxSlot = math.max(0, countProvider() - 1).toDouble();
    if (!_dragging && newIndex != oldIndex) {
      final target = newIndex.toDouble();
      if (_targetSlot != newIndex) {
        _setTransitionTarget(newIndex);
      }
      if (!(_position.isAnimating && _animatingTarget == target)) {
        _animateToSlot(target);
      }
    } else if (_position.value > maxSlot) {
      _position.value = maxSlot;
    }
  }

  void _animateToSlot(double target, {double velocitySlotsPerSecond = 0.0}) {
    _animatingTarget = target;
    final context = contextProvider();
    final duration = context.motionOf(const ZhixinMotion().spring);
    if (duration == Duration.zero) {
      _position.value = target;
      return;
    }
    final simulation = SpringSimulation(
      const ZhixinMotion().flexSpringDescription,
      _position.value,
      target,
      velocitySlotsPerSecond.clamp(-14.0, 14.0),
      snapToEnd: true,
    );
    _position.animateWith(simulation);
  }

  void _setLift(bool active, {double height = 1.0}) {
    final target = active ? height : 0.0;
    final reduce = contextProvider().reduceMotion;
    if (reduce) {
      _lift.value = target;
      return;
    }
    if (_lift.value == target && !_lift.isAnimating) return;
    _lift.animateWith(
      SpringSimulation(
        const ZhixinMotion().lensSpringDescription,
        _lift.value,
        target,
        _lift.velocity,
        snapToEnd: true,
      ),
    );
  }

  /// 点别的项切换时，透镜从原位浮起，行进到目标附近再落回平底。
  void _beginTransit() {
    if (contextProvider().reduceMotion) return;
    _transit = true;
    if (!_pressed) _setLift(true, height: _transitLift);
  }

  double _rawSlotForDx(double dx, double trackWidth) {
    final count = countProvider();
    final slotWidth = trackWidth / count;
    if (slotWidth <= 0) return indexProvider().toDouble();
    final isRtl = Directionality.of(contextProvider()) == TextDirection.rtl;
    final x = isRtl ? trackWidth - dx : dx;
    return x / slotWidth - 0.5;
  }

  double _effectiveOverscrollLimit(double trackWidth) {
    final count = countProvider();
    final maxPx = maxOverscrollPx;
    if (maxPx == null || trackWidth <= 0 || count <= 0) {
      return overscrollLimit;
    }
    final slotWidth = trackWidth / count;
    if (slotWidth <= 0) return overscrollLimit;
    return math.min(overscrollLimit, maxPx / slotWidth);
  }

  double _applyRubberBand(double raw, double trackWidth) {
    final maxSlot = (countProvider() - 1).toDouble();
    final limit = _effectiveOverscrollLimit(trackWidth);
    if (limit <= 0) return raw.clamp(0.0, maxSlot);
    if (raw < 0) {
      final excess = -raw;
      return -limit * (1 - math.exp(-excess / limit));
    }
    if (raw > maxSlot) {
      final excess = raw - maxSlot;
      return maxSlot + limit * (1 - math.exp(-excess / limit));
    }
    return raw;
  }

  /// 手指一按就抬起胶囊，不必等横向拖动识别；抬起后拖动仍然连续跟手。
  void press(bool active) {
    if (!active) {
      final wasPressed = _pressed;
      _pressed = false;
      // 松手时透镜还在行进就让行进自己落地；只有真的按住过当前项才在这里落回。
      if (_dragging || _transit || !wasPressed) return;
      _setLift(false);
      return;
    }
    if (_dragging) return;
    _pressed = true;
    _setLift(true);
  }

  /// 按下的位置落在当前选中项上时才抬起胶囊。
  ///
  /// 胶囊画在选中项下面，按别的项也把它放大，看起来像按错了按钮；抬起只留给真正
  /// 按住的那一枚，按别处与拖动分别交给点击与 [handleDragStart]。
  void pressAt(Offset localPosition, double trackWidth) {
    final count = countProvider();
    final selected = indexProvider();
    if (selected < 0 || count <= 0 || trackWidth <= 0) return;
    final slotWidth = trackWidth / count;
    if (slotWidth <= 0) return;
    final isRtl = Directionality.of(contextProvider()) == TextDirection.rtl;
    final x = isRtl ? trackWidth - localPosition.dx : localPosition.dx;
    if ((x / slotWidth).floor() == selected) press(true);
  }

  void handleDragStart(DragStartDetails details, double trackWidth) {
    final count = countProvider();
    if (count <= 1 || trackWidth <= 0) return;
    _position.stop();
    final touchSlot = _rawSlotForDx(details.localPosition.dx, trackWidth);
    final diff = touchSlot - _position.value;
    // 手指落在当前胶囊附近时保留抓握偏移，避免首帧突跳；落在远处则直接吸附到手指。
    _grabOffset = diff.abs() <= 0.65 ? diff : 0.0;
    _dragStartSlot = indexProvider();
    _lastHapticSlot = _position.value.round().clamp(0, count - 1);
    _dragging = true;
    _transit = false;
    _stretch = 0.0;
    _onPositionChanged();
    onDragStateChanged?.call();
    _setLift(true);
    if (_grabOffset == 0.0) {
      _updateDragPosition(touchSlot, trackWidth);
    }
  }

  void handleDragUpdate(DragUpdateDetails details, double trackWidth) {
    final count = countProvider();
    if (!_dragging || trackWidth <= 0 || count <= 1) return;
    final touchSlot = _rawSlotForDx(details.localPosition.dx, trackWidth);
    final raw = touchSlot - _grabOffset;
    // 拖动距离拉开后逐步衰减抓握偏移，手指指到哪里胶囊就居中到哪里。
    _grabOffset *= 0.82;
    final slotWidth = trackWidth / count;
    final deltaSlots = slotWidth > 0 ? details.delta.dx / slotWidth : 0.0;
    _stretch = (_stretch * 0.65 + deltaSlots * 2.2).clamp(-1.0, 1.0);
    _updateDragPosition(raw, trackWidth);
  }

  void _updateDragPosition(double rawSlot, double trackWidth) {
    final count = countProvider();
    final next = _applyRubberBand(rawSlot, trackWidth);
    _position.value = next;
    final nearest = next.round().clamp(0, count - 1);
    if (nearest != _lastHapticSlot) {
      _lastHapticSlot = nearest;
      ZhixinHaptics.selection();
    }
  }

  void handleDragEnd(DragEndDetails details, double trackWidth) {
    if (!_dragging) return;
    final count = countProvider();
    final currentIndex = indexProvider();
    final slotWidth = trackWidth / count;
    final isRtl = Directionality.of(contextProvider()) == TextDirection.rtl;
    final velocityPx = isRtl
        ? -details.velocity.pixelsPerSecond.dx
        : details.velocity.pixelsPerSecond.dx;
    final velocitySlots = slotWidth > 0 ? velocityPx / slotWidth : 0.0;

    var target = _position.value.round().clamp(0, count - 1);
    if (velocityPx.abs() >= flingVelocity && target == _dragStartSlot) {
      target = (target + (velocityPx > 0 ? 1 : -1)).clamp(0, count - 1);
    }

    _dragging = false;
    _stretch = 0.0;
    _pressed = false;
    onDragStateChanged?.call();
    _setTransitionTarget(target);
    // 松手时离目标还远，透镜保持浮起滑过去，到了再落回平底；已经在位就直接落。
    if ((_position.value - target).abs() > _transitLandDistance &&
        !contextProvider().reduceMotion) {
      _transit = true;
    } else {
      _setLift(false);
    }
    _animateToSlot(target.toDouble(), velocitySlotsPerSecond: velocitySlots);

    if (target != currentIndex) {
      onChange(target);
      _scheduleReconcile(target);
    }
  }

  void handleDragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _stretch = 0.0;
    _pressed = false;
    _transit = false;
    onDragStateChanged?.call();
    _setLift(false);
    final target = indexProvider();
    _setTransitionTarget(target);
    _animateToSlot(target.toDouble());
  }

  void handleTap(int index) {
    final current = indexProvider();
    if (index != current || _targetSlot != index) {
      _setTransitionTarget(index);
      if ((_position.value - index).abs() > _transitLandDistance) {
        _beginTransit();
      }
      _animateToSlot(index.toDouble());
    }
    onChange(index);
    if (index != current) {
      _scheduleReconcile(index);
    }
  }

  void _scheduleReconcile(int target) {
    // 调用方如果未接管这次切换（index 仍停在旧值），下一帧自动弹回原位。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || _dragging) return;
      final actual = indexProvider();
      if (actual != target && _animatingTarget == target.toDouble()) {
        _setTransitionTarget(actual);
        _animateToSlot(actual.toDouble());
      }
    });
  }

  void dispose() {
    _disposed = true;
    _position.removeListener(_onPositionChanged);
    _position.dispose();
    _lift.dispose();
  }
}

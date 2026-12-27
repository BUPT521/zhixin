part of 'zhixin_glass.dart';

/// 底栏和等宽分段控件共用滑动选栏逻辑。只有分段控件的透镜需要浮起。
class ZhixinSlotSliderController {
  ZhixinSlotSliderController({
    required TickerProvider vsync,
    required int initialIndex,
    required this.countProvider,
    required this.indexProvider,
    required this.contextProvider,
    required this.onChange,
    this.enableLift = true,
    this.overscrollLimit = 0.18,
    this.maxOverscrollPx,
    this.flingVelocity = 260.0,
    this.onDragStateChanged,
  }) : _position = AnimationController.unbounded(
         vsync: vsync,
         value: initialIndex.toDouble(),
       ),
       _lift = AnimationController(vsync: vsync),
       _lastHapticSlot = initialIndex,
       _targetSlot = initialIndex,
       _lastFocusPos = initialIndex.toDouble(),
       _lastFocusTarget = initialIndex {
    _position.addListener(_onPositionChanged);
  }

  final int Function() countProvider;
  final int Function() indexProvider;
  final BuildContext Function() contextProvider;
  final ValueChanged<int> onChange;
  final VoidCallback? onDragStateChanged;

  final bool enableLift;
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

  double _lastFocusPos;
  bool _lastFocusDragging = false;
  int _lastFocusTarget;

  /// 手指正按在当前项上。
  bool _pressed = false;

  bool _transit = false;

  Animation<double> get position => _position;
  Animation<double> get lift => _lift;

  /// 任一项变化都要重画胶囊或槽位，复用同一合并列表避免每帧新建。
  late final Listenable listenable = Listenable.merge([_position, _lift]);
  double get liftProgress => _lift.value;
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
    _lastFocusPos = pos;
    _lastFocusDragging = _dragging;
    _lastFocusTarget = _targetSlot;
  }

  void _onPositionChanged() {
    final count = countProvider();
    _ensureSlotState(count);
    final pos = _position.value;
    if (_transit && !_dragging && pos == _targetSlot) {
      _transit = false;
      if (!_pressed) _setLift(false);
    }
    if (_dragging) {
      for (var i = 0; i < count; i++) {
        final focus = _proximityFocus(i, pos);
        _lastFocus[i] = focus;
        _focusCaps[i] = focus;
      }
      _lastFocusPos = pos;
      _lastFocusDragging = true;
      _lastFocusTarget = _targetSlot;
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
    _lastFocusPos = pos;
    _lastFocusDragging = false;
    _lastFocusTarget = _targetSlot;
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
    final pos = _position.value;
    if (pos == _lastFocusPos &&
        _dragging == _lastFocusDragging &&
        _targetSlot == _lastFocusTarget) {
      return _lastFocus[index];
    }
    final raw = _proximityFocus(index, pos);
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

  void _animateToSlot(double target) {
    _animatingTarget = target;
    if (contextProvider().reduceMotion || _position.value == target) {
      _position.value = target;
      return;
    }
    _position.animateTo(
      target,
      duration: enableLift
          ? ZhixinGlassTokens.travel
          : const ZhixinMotion().emphasized,
      curve: enableLift
          ? ZhixinGlassTokens.travelCurve
          : const ZhixinMotion().springSnappy,
    );
  }

  void _setLift(bool active, {bool tapping = false}) {
    if (!enableLift) return;
    final target = active
        ? (tapping ? ZhixinGlassTokens.tappingLift : 1.0)
        : 0.0;
    if (contextProvider().reduceMotion || _lift.value == target) {
      _lift.value = target;
      return;
    }
    // 点按时等位移基本完成再放大，避免透镜放大沿途经过的图标。
    _lift.animateTo(
      target,
      duration: tapping
          ? ZhixinGlassTokens.travel
          : (active ? ZhixinGlassTokens.rise : ZhixinGlassTokens.settle),
      curve: tapping
          ? ZhixinGlassTokens.tappingLiftCurve
          : (active
                ? ZhixinGlassTokens.liftCurve
                : ZhixinGlassTokens.settleCurve),
    );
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
    final isRtl = Directionality.of(contextProvider()) == TextDirection.rtl;
    final velocityPx = isRtl
        ? -details.velocity.pixelsPerSecond.dx
        : details.velocity.pixelsPerSecond.dx;

    var target = _position.value.round().clamp(0, count - 1);
    if (velocityPx.abs() >= flingVelocity && target == _dragStartSlot) {
      target = (target + (velocityPx > 0 ? 1 : -1)).clamp(0, count - 1);
    }

    _dragging = false;
    _stretch = 0.0;
    _pressed = false;
    onDragStateChanged?.call();
    _setTransitionTarget(target);
    _transit = _position.value != target && !contextProvider().reduceMotion;
    if (!_transit) _setLift(false);
    _animateToSlot(target.toDouble());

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
      _transit = _position.value != index && !contextProvider().reduceMotion;
      if (_transit && !_pressed) _setLift(true, tapping: true);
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

part of 'motion.dart';

// 常驻页签栈、换周滑动与像素对齐。

/// 一栏页签子树的显隐：本栏是否当前、外层是否可见，合成之后交给实时查询。
///
/// [TabSlideStack] 给每一栏挂一份：切走时置假，隐藏期间的表变更只记失效、不再
/// 发起查询；切回来置真，订阅补读一次并回填最新结果。嵌套的页面栈把自己的显隐
/// 接到外层这一份上，外栏隐藏时里层也按隐藏处理。
class TabVisibility extends ChangeNotifier implements ReadVisibility {
  TabVisibility({ReadVisibility? parent, bool shown = true})
    : _parent = parent,
      _shown = shown,
      _value = shown && (parent?.value ?? true) {
    _parent?.addListener(_sync);
  }

  ReadVisibility? _parent;
  bool _shown;
  bool _value;

  @override
  bool get value => _value;

  /// 本栏是不是当前页签。
  bool get shown => _shown;
  set shown(bool next) {
    if (_shown == next) return;
    _shown = next;
    _sync();
  }

  /// 外层的显隐；嵌套的页面栈在构建时接上外栏的这一份。
  ReadVisibility? get parent => _parent;
  set parent(ReadVisibility? next) {
    if (identical(_parent, next)) return;
    _parent?.removeListener(_sync);
    _parent = next;
    next?.addListener(_sync);
    _sync();
  }

  void _sync() {
    final next = _shown && (_parent?.value ?? true);
    if (next == _value) return;
    _value = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _parent?.removeListener(_sync);
    _parent = null;
    super.dispose();
  }
}

/// 当前页签子树的显隐；二级页面没有页签栈，返回空，读取按始终可见处理。
ReadVisibility? tabVisibilityOf(BuildContext context) => context
    .dependOnInheritedWidgetOfExactType<_TabVisibilityScope>()
    ?.visibility;

/// 把一栏的显隐交给这一栏的子树；显隐变化走 [TabVisibility] 的通知，不重建子树。
class _TabVisibilityScope extends InheritedWidget {
  const _TabVisibilityScope({required this.visibility, required super.child});

  final TabVisibility visibility;

  @override
  bool updateShouldNotify(_TabVisibilityScope oldWidget) =>
      !identical(oldWidget.visibility, visibility);
}

/// 底栏与页面内页签用的常驻页面栈：换页时新页从切换方向滑入，
/// 旧页向相反方向滑出，其余页面保持原状态（输入、筛选与滚动位置都不丢）。
///
/// 每一页都按同一层结构包起来，结构不随切换变化，否则切页时其余页面的状态
/// 会被重建。位移只移动包在重绘边界外的一层，动画期间不重画整页内容；非当前
/// 页关掉 [TickerMode]，隐藏的转圈与生成中提示暂停而不是销毁；没有参与本次
/// 切换的页面连语义一起隐藏，点击与读屏不会落到看不见的页面上。
///
/// 位移取整幅页宽：切到更靠右的一页时新页从右侧进来、旧页向左出去，切回左边
/// 时方向相反；两页在切换途中首尾相接，同一时刻只有一半屏幕在换内容。
///
/// 传入 [onSwipe] 之后，这一层还接左右划动：拖动途中两页跟着手指走，松手按
/// 划过的比例与划过时的速度决定切过去还是退回原处；到头的一侧与调用方挡住的
/// 一侧只跟一小段，松手弹回。上一趟落位还没走完时也能接着划：这一层从手指
/// 按下的位置接着走，翻页按手指从已经定下的那一页起划了多远算，同向连着划可以
/// 走过两页，反向则退回去。点选相隔一栏以上的跨栏切换途中同样可以接手，手指推动
/// 的是这一趟的进度，松手按进度决定走完还是退回。调用方收到 [onSwipe] 之后要
/// 把 [index] 换成传过去的那一页，位移才能在划到的位置落定。页面里能横向滚动的
/// 内容先接走横拖，两者之间由手势竞技场裁决。
///
/// 传入 [canSwipeTo] 之后，调用方还能挡住某一页：被挡住的方向只跟一小段，松手
/// 弹回，不切换，用在条件还没满足的步骤上，例如写盘还没完成时不能划到
/// 下一步。
class TabSlideStack extends StatefulWidget {
  const TabSlideStack({
    super.key,
    required this.index,
    required this.children,
    this.onSwipe,
    this.canSwipeTo,
  });

  final int index;
  final List<Widget> children;

  /// 左右划到相邻一页时要去的那一页；为空时这一层不接划动，只按 [index] 切换。
  final ValueChanged<int>? onSwipe;

  /// 拖动时能不能划向某一页；为空时只看有没有相邻的一页。被挡住的方向不跟手，
  /// 松手也不切换。
  final bool Function(int index)? canSwipeTo;

  @override
  State<TabSlideStack> createState() => _TabSlideStackState();
}

class _TabSlideStackState extends State<TabSlideStack>
    with SingleTickerProviderStateMixin {
  /// 划过整幅页宽的这个比例就切到相邻的一页。
  static const double _commitProgress = 0.35;

  /// 划过的比例不够时，同方向划得比这个速度（逻辑像素每秒）快也切过去。
  static const double _commitVelocity = 300;

  /// 拖到头或者拖到调用方挡住的一侧时，手指位移按这个比例折算，松手弹回。
  static const double _overscrollRatio = 0.32;

  /// 折算之后最多拖出这么远，按页宽算。
  static const double _overscrollLimit = 0.3;

  /// 0 到 1 的进度：落位按 [_settleStart] 到 [_settleEnd] 换算成页位置，跨栏
  /// 切换直接当两页之间的进度用。
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 1,
  );

  /// 跨栏切换里滑入与滑出的两页；不在这种切换途中时都为空。跨过中间几页的
  /// 切换没有连续的页位置与之对应，仍按一对页面滑入滑出，但途中可以被手指
  /// 接手，接手之后推动的就是这两页的进度。
  int? _entering;
  int? _leaving;

  /// 跨栏切换的方向：正数从右侧进入（切到更靠右的一栏），负数从左侧进入。
  double _direction = 1;

  /// 手指是否还按在屏上。
  bool _dragging = false;

  /// 这一次拖动接手的是跨栏切换的两页，而不是页位置。
  bool _draggingPair = false;

  /// 接手跨栏切换时手指按下那一刻的进度。
  double _pairDragFrom = 0;

  /// 手指累计横移，向右为正；松手之后归零。
  double _dragDx = 0;

  /// 手指按下时的页位置，松手按相对它的位移决定落到哪一页。
  double _dragFrom = 0;

  /// 手指按在屏上时的页位置：0 表示第 0 页与屏幕对齐，0.5 停在第 0、1 页之间。
  double _dragPosition = 0;

  /// 本次拖动开始时已经定下的那一页：翻页按手指从这一页起划了多远来算，而不是按
  /// 上一趟落位动画停在半路的页位置算。
  double _dragAnchor = 0;

  /// 本次拖动可以到达的页位置下限与上限：到头的一侧与调用方挡住的一侧在这里
  /// 折算阻尼，松手弹回。
  double _reachMin = 0;
  double _reachMax = 0;

  /// 落位的两个端点：进度 0 对应 [_settleStart]，进度 1 对应 [_settleEnd]。
  /// 落定之后两者都等于当前页的序号。
  double _settleStart = 0;
  double _settleEnd = 0;

  /// 划动松手之后要去的那一页，等调用方把 [TabSlideStack.index] 换过来确认。
  int? _swipeTarget;

  /// 双栏同屏滑动时为各栏隔离毛玻璃背景采样，静止时复用祖先 [BackdropGroup]。
  final List<BackdropKey> _tabBackdropKeys = [];

  BackdropKey _backdropKeyFor(int index) {
    while (_tabBackdropKeys.length <= index) {
      _tabBackdropKeys.add(BackdropKey());
    }
    return _tabBackdropKeys[index];
  }

  @override
  void initState() {
    super.initState();
    _settleStart = widget.index.toDouble();
    _settleEnd = _settleStart;
    _controller.addStatusListener(_settle);
  }

  /// 播完把这一趟的临时状态收掉：跨栏切换撤下滑出去的那一页，相邻两页的落位
  /// 停在终点。
  void _settle(AnimationStatus status) {
    if (status != AnimationStatus.completed &&
        status != AnimationStatus.dismissed) {
      return;
    }
    if (_dragging) return;
    final index = widget.index.toDouble();
    if (_leaving != null) {
      final entering = _entering!;
      // 停在进度那一头对应的那一页：走完停在进入的一页，退回停在原来的一页。
      final settled = _controller.value >= 0.5 ? entering : _leaving!;
      setState(() {
        _entering = null;
        _leaving = null;
        _settleStart = settled.toDouble();
        _settleEnd = _settleStart;
      });
      // 调用方没把 index 换成停下那一页时，原路退回它现在的那一页。
      if (settled != widget.index) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final index = widget.index.toDouble();
          if ((_settleEnd - index).abs() < 0.0001) return;
          _swipeTarget = null;
          _settleTo(_settleEnd, index, speedPxPerSec: 500);
        });
      }
      return;
    }
    final target = _swipeTarget;
    if (target != null) {
      // 换页由调用方在收到 [TabSlideStack.onSwipe] 之后做。这一趟已经落定，
      // 调用方还没换过来就算没接住：从停下的位置弹回当前页。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _swipeTarget != target) return;
        _swipeTarget = null;
        _settleTo(_settleEnd, widget.index.toDouble(), speedPxPerSec: 500);
      });
      return;
    }
    if ((_settleEnd - index).abs() > 0.0001) {
      setState(() {
        _settleStart = index;
        _settleEnd = index;
      });
    }
  }

  /// 用临界阻尼物理弹簧把进度从 [from] 拉到 [to]：保留松手初速度，按临界阻尼
  /// 上界约束速度避免过冲。
  void _springTo({
    required double from,
    required double to,
    double velocity = 0,
    double speedPxPerSec = 0,
  }) {
    const motion = ZhixinMotion();
    final base = motion.springSnappyDescription;
    final boost = 1.0 + (speedPxPerSec / 650).clamp(0.0, 3.0);
    final stiffness = base.stiffness * boost;
    final omega = math.sqrt(stiffness / base.mass);
    final spring = SpringDescription(
      mass: base.mass,
      stiffness: stiffness,
      damping: 2.0 * base.mass * omega,
    );
    final maxVelocity = omega * (to - from).abs();
    final clamped = to >= from
        ? velocity.clamp(0.0, maxVelocity)
        : velocity.clamp(-maxVelocity, 0.0);
    _controller.animateWith(
      SpringSimulation(
        spring,
        from,
        to,
        clamped,
        snapToEnd: true,
        tolerance: const Tolerance(distance: 0.001, velocity: 0.01),
      ),
    );
  }

  /// 把页位置从 [from] 拉到 [to]：换算成同一条弹簧的进度，松手瞬间位移与速度
  /// 都连续。
  void _settleTo(
    double from,
    double to, {
    double velocityPages = 0,
    double speedPxPerSec = 0,
  }) {
    _settleStart = from;
    _settleEnd = to;
    final distance = to - from;
    if (distance.abs() < 0.0005 && velocityPages.abs() < 0.01) {
      _controller.stop();
      _controller.value = 1;
      return;
    }
    final velocity = distance.abs() > 0.0005 ? velocityPages / distance : 0.0;
    _springTo(from: 0, to: 1, velocity: velocity, speedPxPerSec: speedPxPerSec);
  }

  /// 当前画面的页位置：跨栏切换按一对页面的进度换算，拖动时取手指位置，其余
  /// 情况按落位端点换算。
  double _currentPosition(int index) {
    final leaving = _leaving;
    if (leaving != null) {
      return leaving + _controller.value.clamp(0.0, 1.0) * _direction;
    }
    if (_dragging) return _dragPosition;
    return _settleStart + (_settleEnd - _settleStart) * _controller.value;
  }

  @override
  void didUpdateWidget(covariant TabSlideStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index == widget.index) return;
    // 划动松手之后调用方把 [TabSlideStack.index] 换成了手指选中的那一页：这一趟
    // 位移已经在播，或者已经停在目标位置，不重新播一次。
    if (widget.index == _swipeTarget) {
      _swipeTarget = null;
      return;
    }
    final from = _currentPosition(oldWidget.index);
    _swipeTarget = null;
    _dragging = false;
    _draggingPair = false;
    _dragDx = 0;
    // 跨过中间几页的切换没有连续的页位置可接，仍按一对页面滑入滑出。
    if ((widget.index - oldWidget.index).abs() > 1 || _leaving != null) {
      _slideWholePages(oldWidget.index, widget.index);
      return;
    }
    _slideAdjacent(from, widget.index);
  }

  /// 相邻两页之间的程序切换：从当前页位置接着拉过去，途中再换一栏也不跳回起点。
  void _slideAdjacent(double from, int to) {
    _entering = null;
    _leaving = null;
    final wasAnimating = _controller.isAnimating;
    final progressVelocity = wasAnimating ? _controller.velocity : 0.0;
    final pagesVelocity = progressVelocity * (_settleEnd - _settleStart);
    const motion = ZhixinMotion();
    final duration = context.motionOf(motion.emphasized);
    if (duration == Duration.zero) {
      _settleStart = to.toDouble();
      _settleEnd = to.toDouble();
      _controller.stop();
      _controller.value = 1;
      return;
    }
    _settleStart = from;
    _settleEnd = to.toDouble();
    if (wasAnimating) {
      final distance = _settleEnd - _settleStart;
      _springTo(
        from: 0,
        to: 1,
        velocity: distance.abs() > 0.0005 ? pagesVelocity / distance : 0.0,
        speedPxPerSec: pagesVelocity.abs() * _pageWidth,
      );
      return;
    }
    _controller.value = 0;
    _controller.animateTo(1, duration: duration, curve: motion.springSnappy);
  }

  /// 跨过中间几页的程序切换：新页从切换方向滑入，旧页向相反方向滑出。
  void _slideWholePages(int from, int to) {
    final reverseInterrupt =
        _controller.isAnimating &&
        !_dragging &&
        to == _leaving &&
        from == _entering;
    final progress = _controller.value.clamp(0.0, 1.0);
    final velocity = _controller.velocity;
    const motion = ZhixinMotion();
    final duration = context.motionOf(motion.emphasized);
    if (duration == Duration.zero) {
      // 先跳到进度 1：这一步会把上一次没播完的配对收掉。
      _controller.stop();
      _controller.value = 1;
      _entering = null;
      _leaving = null;
      _settleStart = to.toDouble();
      _settleEnd = to.toDouble();
      return;
    }
    if (reverseInterrupt) {
      // 反向打断时从当前画面的对偶进度接着拉回，不把两页硬跳回起点。
      final start = (1.0 - progress).clamp(0.0, 1.0);
      _controller.value = start;
      _springTo(from: start, to: 1, velocity: -velocity);
    } else {
      _controller.value = 0;
      _controller.animateTo(1, duration: duration, curve: motion.springSnappy);
    }
    // 配对要放在改进度之后：进度落到 0 或 1 会触发终态收尾，先设的配对会被它清掉。
    _entering = to;
    _leaving = from;
    _direction = to > from ? 1 : -1;
  }

  /// 页宽：最近一次布局的整幅宽度，划动按它换算页位置。布局与 build 期间读不到
  /// `context.size`，所以由 [LayoutBuilder] 记下来。
  double _pageWidth = 0;

  /// 最近一次布局时的设备像素比，位移对齐到像素要用。
  double _dpr = 1;

  /// 滑动层逐帧的位移来源。闭包在 [initState] 里建一次，身份不变，滑动层因此可以
  /// 被缓存复用；每帧要几个像素由它按当下状态现算。
  late final double Function(int index) _dxAt = _dxAtForIndex;

  /// 拖动时页位置的来源。
  ///
  /// 拖动不走 [_controller]：页位置每帧只改 [_dragPosition] 并通过 [_dragTicks]
  /// 通知滑动层，落位走弹簧时才把进度放进控制器。
  final _DragTicks _dragTicks = _DragTicks();

  /// 控制器与拖动帧合成的单一监听源，避免在 build 里重复创建 merge 对象。
  late final Listenable _slideListenable = Listenable.merge([
    _controller,
    _dragTicks,
  ]);

  /// 最近一次 build 读到的祖先 [BackdropGroup] key，避免每帧动画都向上查找。
  BackdropKey? _parentBackdropKey;

  /// 缓存的外层 [Stack] 与上一次构造它时的离散状态；状态未变时直接复用。
  Widget? _cachedStack;
  bool? _cachedPair;
  bool? _cachedSliding;
  int? _cachedIndex;
  BackdropKey? _cachedParentBackdropKey;
  List<Widget>? _cachedChildren;

  /// 每一栏上一帧用的层：只有选中、参与本次切换、背景采样与子节点变了才换新的，
  /// 位移交给层内部的 `AnimatedBuilder`。这样切栏动画每帧只重建四个只含一个
  /// `Transform` 的 builder，不会重建 `HeroMode`、`TickerMode` 那一串包裹层。
  final List<_TabLayer?> _layerCache = [];

  double _dxAtForIndex(int index) {
    final leaving = _leaving;
    final entering = _entering;
    final pair = leaving != null && entering != null && entering != leaving;
    final progress = _controller.value;
    final width = _pageWidth;
    final position = pair
        ? 0.0
        : _dragging
        ? _dragPosition
        : _settleStart + (_settleEnd - _settleStart) * progress;
    final dx = pair
        ? index == entering
              ? (1 - progress) * width * _direction
              : index == leaving
              ? -progress * width * _direction
              : 0.0
        : (index - position) * width;
    return _snapToPixel(dx, _dpr);
  }

  /// 横拖超过系统的最小距离之后从这里开始。上一趟落位还没走完时也从这里接手：
  /// 先按当前页位置停住，再接着手指走，所以可以连着划。跨栏切换途中接手的是
  /// 那两页的进度，因为没有连续的页位置可以接。
  void _onDragStart(DragStartDetails details) {
    if (_dragging) return;
    final leaving = _leaving;
    if (leaving != null) {
      _controller.stop();
      _dragging = true;
      _draggingPair = true;
      _pairDragFrom = _controller.value.clamp(0.0, 1.0);
      _dragDx = 0;
      _dragTicks.tick();
      return;
    }
    final from = _currentPosition(widget.index);
    _controller.stop();
    _dragging = true;
    _draggingPair = false;
    _dragDx = 0;
    _dragFrom = from;
    _dragPosition = from;
    // 上一次划动已经提交、调用方还没把 index 换过来时，按提交的那一栏算范围。
    final anchor = _swipeTarget ?? widget.index;
    // 上一趟落位还没走完时手指就接手了：页位置这时与已经定下的那一页差着一截，
    // 翻页判定与到头阻尼都先把这一截补回来，按手指从那一页起划了多远来算。不补
    // 的话，连着划两次时第二次的位移有一半花在走完上一趟动画上，一次正常的划动
    // 只挪小半页，看起来像没反应。
    _dragAnchor = anchor.toDouble();
    final downBlocked =
        anchor > 0 && widget.canSwipeTo?.call(anchor - 1) == false;
    final upBlocked =
        anchor < widget.children.length - 1 &&
        widget.canSwipeTo?.call(anchor + 1) == false;
    final lowest = downBlocked ? anchor.toDouble() : anchor - 1.0;
    final highest = upBlocked ? anchor.toDouble() : anchor + 1.0;
    _reachMin = math.max(0.0, lowest);
    _reachMax = math.min(widget.children.length - 1.0, highest);
    // 手指按着也算一趟没走完的过渡：页面等落定之后再回填内容。
    _controller.value = 0.5;
  }

  /// 拖到头或者拖到调用方挡住的一侧时按比例折算，越往外越拖不动，松手弹回。
  double _resist(double raw) {
    if (raw < _reachMin) {
      final over = math.min(
        (_reachMin - raw) * _overscrollRatio,
        _overscrollLimit,
      );
      return _reachMin - over;
    }
    if (raw > _reachMax) {
      final over = math.min(
        (raw - _reachMax) * _overscrollRatio,
        _overscrollLimit,
      );
      return _reachMax + over;
    }
    return raw;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_dragging) return;
    _dragDx += details.delta.dx;
    final width = _pageWidth;
    if (width <= 0) return;
    if (_draggingPair) {
      final next = (_pairDragFrom - _dragDx / width * _direction).clamp(
        0.0,
        1.0,
      );
      if (next != _controller.value) _controller.value = next;
      return;
    }
    // 阻尼按相对已定下的那一页算：手指接手时页位置可能与那一页差着一截，
    // 照原样的页位置算，能划的距离会先被这段差吃掉。
    final pending = _dragFrom - _dragAnchor;
    final next = _resist(_dragFrom - _dragDx / width - pending) + pending;
    if (next == _dragPosition) return;
    _dragPosition = next;
    // 页位置只存在状态里，控制器不动，位移要另外通知一次。
    _dragTicks.tick();
  }

  void _onDragCancel() => _onDragEnd(DragEndDetails());

  void _onDragEnd(DragEndDetails details) {
    if (!_dragging) return;
    final width = _pageWidth;
    final velocityX = details.primaryVelocity ?? 0;
    if (_draggingPair) {
      _onPairDragEnd(velocityX, width);
      return;
    }
    _dragging = false;
    final position = _dragPosition;
    final shift = position - _dragFrom;
    // 页位置增加的方向与手指方向相反：手指往左划，页位置往右一页走。
    final direction = shift.abs() > 0.0005
        ? shift.sign
        : (velocityX == 0 ? 0.0 : -velocityX.sign);
    // 翻页判定用的页位置：起手时上一趟落位还没走完，页位置与已经定下的那一页差
    // 着一段，判定先把这段补回来，按手指从那一页起划出的距离算。
    final judged = position - (_dragFrom - _dragAnchor);
    // 往划动方向露出的那一页占了几成；够三成五，或者同方向划得够快，就翻过去。
    final reveal = direction > 0
        ? judged - judged.floorToDouble()
        : judged.ceilToDouble() - judged;
    final fast = direction != 0 && -velocityX * direction >= _commitVelocity;
    final int target;
    if (direction != 0 && (reveal >= _commitProgress || fast)) {
      target = direction > 0 ? judged.floor() + 1 : judged.ceil() - 1;
    } else {
      target = judged.round();
    }
    // 落点还要落在本次拖动能到的范围里：挡住的一侧与到头的一侧快速划过也不切。
    final targetIndex = math.max(
      _reachMin.round(),
      math.min(_reachMax.round(), target),
    );
    final reduce = context.reduceMotion;
    final velocityPages = width > 0 ? -velocityX / width : 0.0;
    // 目标页先记下：调用方换页之后，这一趟落位由 [didUpdateWidget] 确认。
    if (targetIndex != widget.index) _swipeTarget = targetIndex;
    if (reduce) {
      _settleStart = targetIndex.toDouble();
      _settleEnd = targetIndex.toDouble();
      _controller.value = 1;
    } else {
      _settleTo(
        position,
        targetIndex.toDouble(),
        velocityPages: velocityPages,
        speedPxPerSec: velocityX.abs(),
      );
    }
    if (targetIndex == widget.index) return;
    widget.onSwipe?.call(targetIndex);
  }

  /// 接手跨栏切换之后松手：这一趟走过三成五，或者顺着它划得够快，就走完；否则
  /// 退回起点。点选的时候调用方已经把 index 换成了目标那一栏，退回时要把 index
  /// 换回原来那一栏。
  void _onPairDragEnd(double velocityX, double width) {
    _dragging = false;
    _draggingPair = false;
    final entering = _entering;
    final leaving = _leaving;
    if (entering == null || leaving == null) return;
    final progress = _controller.value.clamp(0.0, 1.0);
    // 两页与手指同速：这一趟前进方向上的速度就是手指速度。
    final forwardSpeed = -velocityX * _direction;
    final velocity = width > 0 ? forwardSpeed / width : 0.0;
    if (progress >= _commitProgress || forwardSpeed >= _commitVelocity) {
      _springTo(
        from: progress,
        to: 1,
        velocity: velocity,
        speedPxPerSec: forwardSpeed.abs(),
      );
      if (entering != widget.index) {
        _swipeTarget = entering;
        widget.onSwipe?.call(entering);
      }
      return;
    }
    _springTo(
      from: progress,
      to: 0,
      velocity: velocity,
      speedPxPerSec: forwardSpeed.abs(),
    );
    if (leaving != widget.index) {
      _swipeTarget = leaving;
      widget.onSwipe?.call(leaving);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _dragTicks.dispose();
    super.dispose();
  }

  /// 按宽度与子节点缓存下来的这一份滑动层。
  ///
  /// [LayoutBuilder] 在约束变化时重建子树，而键盘每起落一帧都会改变内容区高度；
  /// 宽度与子节点都没变时把上一次的 widget 原样返回，四栏（以及栏里的页面骨架）
  /// 就不会跟着一次键盘动画被重建二十遍。宽度变了（旋转、改窗口大小），或者调用
  /// 方换了一组子节点，才重建一次。
  Widget? _slidingLayers;
  double? _slidingLayersWidth;
  List<Widget>? _slidingLayersChildren;
  int? _slidingLayersIndex;
  BackdropKey? _slidingLayersParentBackdropKey;

  bool _visibleUnchanged({required bool pair, required double position}) {
    if (_layerCache.length != widget.children.length) return false;
    for (var i = 0; i < widget.children.length; i++) {
      final cached = _layerCache[i];
      if (cached == null) return false;
      final visible = pair
          ? i == _entering || i == _leaving
          : (i - position).abs() < 1;
      if (cached.visible != visible) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    _dpr = dpr;
    final parentBackdropKey = BackdropGroup.of(context)?.backdropKey;
    _parentBackdropKey = parentBackdropKey;
    final stack = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        _pageWidth = width;
        if (_slidingLayers case final cached?
            when _slidingLayersWidth == width &&
                identical(_slidingLayersChildren, widget.children) &&
                _slidingLayersIndex == widget.index &&
                identical(_slidingLayersParentBackdropKey, parentBackdropKey)) {
          return cached;
        }
        _slidingLayersWidth = width;
        _slidingLayersChildren = widget.children;
        _slidingLayersIndex = widget.index;
        _slidingLayersParentBackdropKey = parentBackdropKey;
        return _slidingLayers = AnimatedBuilder(
          animation: _slideListenable,
          builder: (context, _) {
            final leaving = _leaving;
            final entering = _entering;
            final pair =
                leaving != null && entering != null && entering != leaving;
            final progress = _controller.value;
            final position = pair
                ? 0.0
                : _dragging
                ? _dragPosition
                : _settleStart + (_settleEnd - _settleStart) * progress;
            // 两页同时画在屏上时各栏独立采样背景，静止时复用祖先那一份。
            final sliding = pair || _dragging || _controller.isAnimating;
            final resolvedParentKey = _parentBackdropKey;
            if (_cachedStack != null &&
                _cachedPair == pair &&
                _cachedSliding == sliding &&
                _cachedIndex == widget.index &&
                identical(_cachedParentBackdropKey, resolvedParentKey) &&
                identical(_cachedChildren, widget.children) &&
                _visibleUnchanged(pair: pair, position: position)) {
              return _cachedStack!;
            }
            final layers = <Widget>[];
            for (var i = 0; i < widget.children.length; i++) {
              layers.add(
                _layerFor(
                  i,
                  pair: pair,
                  position: position,
                  sliding: sliding,
                  parentBackdropKey: resolvedParentKey,
                ),
              );
            }
            if (_layerCache.length > widget.children.length) {
              _layerCache.removeRange(
                widget.children.length,
                _layerCache.length,
              );
            }
            _cachedPair = pair;
            _cachedSliding = sliding;
            _cachedIndex = widget.index;
            _cachedParentBackdropKey = resolvedParentKey;
            _cachedChildren = widget.children;
            return _cachedStack = Stack(fit: StackFit.expand, children: layers);
          },
        );
      },
    );
    if (widget.onSwipe == null) return stack;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      onHorizontalDragCancel: _onDragCancel,
      child: stack,
    );
  }

  /// 取出（必要时新建）某一栏的滑动层。
  ///
  /// 位移、图层位置这些逐帧变化的量不进构造函数，层内部的 `AnimatedBuilder` 每帧
  /// 自己取；这里只比选中、是否参与本次切换、背景采样与子节点这四项，没变就原样
  /// 返回上一次的 widget，子树不重建。
  Widget _layerFor(
    int i, {
    required bool pair,
    required double position,
    required bool sliding,
    required BackdropKey? parentBackdropKey,
  }) {
    final active = i == widget.index;
    final visible = pair
        ? i == _entering || i == _leaving
        : (i - position).abs() < 1;
    final backdropKey = !sliding && parentBackdropKey != null
        ? parentBackdropKey
        : _backdropKeyFor(i);
    final child = widget.children[i];
    final cached = i < _layerCache.length ? _layerCache[i] : null;
    if (cached != null &&
        cached.active == active &&
        cached.visible == visible &&
        cached.index == i &&
        identical(cached.backdropKey, backdropKey) &&
        identical(cached.child, child) &&
        identical(cached.animation, _controller) &&
        identical(cached.slideListenable, _slideListenable) &&
        identical(cached.dxAt, _dxAt)) {
      return cached;
    }
    final layer = _TabLayer(
      active: active,
      visible: visible,
      index: i,
      backdropKey: backdropKey,
      animation: _controller,
      slideListenable: _slideListenable,
      dxAt: _dxAt,
      child: child,
    );
    while (_layerCache.length <= i) {
      _layerCache.add(null);
    }
    _layerCache[i] = layer;
    return layer;
  }
}

class _TabLayer extends StatefulWidget {
  const _TabLayer({
    required this.active,
    required this.visible,
    required this.index,
    required this.backdropKey,
    required this.animation,
    required this.slideListenable,
    required this.dxAt,
    required this.child,
  });

  final bool active;

  /// 是否参与本次切换；不参与时保留状态，但不布局、不绘制，也不占语义。
  final bool visible;

  /// 本栏在底栏里的序号。
  final int index;

  final BackdropKey backdropKey;

  /// 落位与点选时逐帧推动位移的动画。
  final Animation<double> animation;

  /// 动画与拖动帧合成后的共享监听源；不可见时层不订阅它。
  final Listenable slideListenable;

  /// 本栏逐帧的水平位移，正数向右；由宿主按当下状态现算。
  final double Function(int index) dxAt;

  final Widget child;

  @override
  State<_TabLayer> createState() => _TabLayerState();
}

class _TabLayerState extends State<_TabLayer> {
  /// 这一栏子树的显隐，页面据此停读与补读。
  TabVisibility? _visibility;
  ReadVisibility? _parent;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final parent = tabVisibilityOf(context);
    if (_visibility == null) {
      _parent = parent;
      _visibility = TabVisibility(parent: parent, shown: widget.active);
    } else if (!identical(parent, _parent)) {
      _parent = parent;
      _visibility!.parent = parent;
    }
  }

  @override
  void didUpdateWidget(covariant _TabLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _visibility?.shown = widget.active;
  }

  @override
  void dispose() {
    _visibility?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _TabVisibilityScope(
    visibility: _visibility!,
    child: _TabStage(
      visible: widget.visible,
      // 滑出的那一栏还在画面上，但它已经不是当前页：控件查找、读屏与测试按
      // 原来的口径只看得到当前栏。
      onstage: widget.active,
      // 底栏几栏与页内页签都常驻在同一个路由子树里，不同栏可能给出同名 Hero
      // 标签（“继续上次”的卡片与记录列表里的同一条记录都指向同一个学习页）。
      // 共享元素只在当前可见的一栏参与转场，隐藏栏的标签不进入这一层的 Hero
      // 查找，从任一栏推入的页面都能与可见栏正确配对。
      child: HeroMode(
        enabled: widget.active,
        child: ExcludeFocus(
          excluding: !widget.active,
          child: TickerMode(
            enabled: widget.active,
            child: PrimaryScrollScope(
              active: widget.active,
              child: AnimatedBuilder(
                // 不可见栏保持同一树位以免丢失状态，但切到永不变动的监听源，
                // 动画与拖动期间跳过位移计算和 Transform 重建。
                animation: widget.visible
                    ? widget.slideListenable
                    : kAlwaysCompleteAnimation,
                // 子树放进重绘边界：动画期间每帧只移动这一层，不重画页面内容。
                // 上面那一串包裹层都不随动画变化，放在 builder 的 child 里只建
                // 一次；每帧新建的只有一个 Transform。
                child: RepaintBoundary(
                  child: BackdropGroup(
                    backdropKey: widget.backdropKey,
                    child: TabTransition(
                      animation: widget.animation,
                      child: widget.child,
                    ),
                  ),
                ),
                builder: (context, child) => Transform.translate(
                  offset: Offset(
                    widget.visible ? widget.dxAt(widget.index) : 0.0,
                    0,
                  ),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// 拖动时页位置变化的通知源：拖动不走动画控制器，位移动画要另有一条通道才会逐帧
/// 刷新。`_TabSlideStackState` 在每次页位置变化后调一次 [tick]。
class _DragTicks extends ChangeNotifier {
  void tick() => notifyListeners();
}

/// 协调点击当前已选中底栏标签页时的平滑回顶动作。
///
/// 宿主（如 [HomeShell]）挂一个 [ScrollToTopScope]，当前可见栏内的
/// [PrimaryScrollScope] 自动登记进来；再次点按当前底栏标签页时调用
/// [scrollActiveToTop]，只滚动当前可见且不在顶部的列表。
class ScrollToTopController {
  final List<bool Function()> _handlers = [];

  void _register(bool Function() handler) {
    if (!_handlers.contains(handler)) _handlers.add(handler);
  }

  void _unregister(bool Function() handler) {
    _handlers.remove(handler);
  }

  /// 让当前可见且不在顶部的主列表平滑滚回顶部；有列表发生滚动时返回 true。
  bool scrollActiveToTop() {
    var scrolled = false;
    for (final handler in List<bool Function()>.of(_handlers)) {
      if (handler()) scrolled = true;
    }
    return scrolled;
  }
}

/// 将 [ScrollToTopController] 传递给子树中的 [PrimaryScrollScope]。
class ScrollToTopScope extends InheritedWidget {
  const ScrollToTopScope({
    required this.controller,
    required super.child,
    super.key,
  });

  final ScrollToTopController controller;

  static ScrollToTopController? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ScrollToTopScope>()?.controller;

  @override
  bool updateShouldNotify(ScrollToTopScope oldWidget) =>
      oldWidget.controller != controller;
}

/// 为所在子树提供独立的 [PrimaryScrollController]，避免常驻多栏同时挂载时
/// 争抢路由级主滚动控制器，并在 iOS / macOS 点击状态栏或再次点击当前底栏时
/// 将当前可见栏滚回顶部。
class PrimaryScrollScope extends StatefulWidget {
  const PrimaryScrollScope({
    super.key,
    this.controller,
    this.active = true,
    required this.child,
  });

  final ScrollController? controller;
  final bool active;
  final Widget child;

  @override
  State<PrimaryScrollScope> createState() => _PrimaryScrollScopeState();
}

class _PrimaryScrollScopeState extends State<PrimaryScrollScope>
    with WidgetsBindingObserver {
  ScrollController? _ownedController;
  ScrollToTopController? _scrollToTop;
  bool _tickerEnabled = true;
  bool _routeCurrent = true;

  ScrollController get _controller =>
      widget.controller ?? (_ownedController ??= ScrollController());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final nextHost = ScrollToTopScope.maybeOf(context);
    if (nextHost != _scrollToTop) {
      _scrollToTop?._unregister(_scrollToTopIfActive);
      _scrollToTop = nextHost;
      _scrollToTop?._register(_scrollToTopIfActive);
    }
  }

  @override
  void didUpdateWidget(covariant PrimaryScrollScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == null && widget.controller != null) {
      _ownedController?.dispose();
      _ownedController = null;
    }
  }

  @override
  void dispose() {
    _scrollToTop?._unregister(_scrollToTopIfActive);
    WidgetsBinding.instance.removeObserver(this);
    _ownedController?.dispose();
    super.dispose();
  }

  bool _scrollToTopIfActive() {
    if (!mounted || !widget.active || !_tickerEnabled || !_routeCurrent) {
      return false;
    }
    final controller = _controller;
    if (!controller.hasClients || controller.positions.length != 1) {
      return false;
    }
    if (controller.offset <= 0) return false;
    final duration = context.motionOf(const Duration(milliseconds: 500));
    if (duration == Duration.zero) {
      controller.jumpTo(0);
    } else {
      unawaited(
        controller.animateTo(
          0,
          duration: duration,
          curve: const ZhixinMotion().release,
        ),
      );
    }
    return true;
  }

  @override
  void handleStatusBarTap() {
    _scrollToTopIfActive();
  }

  @override
  Widget build(BuildContext context) =>
      PrimaryScrollController(controller: _controller, child: widget.child);
}

/// 一栏在页面栈里的显隐：控制是否布局、绘制，以及控件查找能否看到它。
///
/// 与 [Offstage] 的区别是多了 [onstage]：滑出的那一栏仍然布局与绘制，但已经
/// 不是当前页，控件查找、读屏与测试和 [IndexedStack] 一样只看得到当前栏。
class _TabStage extends Offstage {
  const _TabStage({
    required this.onstage,
    required bool visible,
    required super.child,
  }) : super(offstage: !visible);

  final bool onstage;

  @override
  _TabStageElement createElement() => _TabStageElement(this);
}

class _TabStageElement extends SingleChildRenderObjectElement {
  _TabStageElement(_TabStage super.widget);

  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {
    if ((widget as _TabStage).onstage) super.debugVisitOnstageChildren(visitor);
  }
}

/// 将位移对齐到物理像素网格，减少横滑期间文字笔画与卡片边缘的亚像素闪烁。
double _snapToPixel(double value, double devicePixelRatio) =>
    devicePixelRatio > 0
    ? (value * devicePixelRatio).roundToDouble() / devicePixelRatio
    : value;

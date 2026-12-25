part of 'motion.dart';

// 路由过渡、内容淡入展开与按下反馈。

/// 把当前栏的切换动画交给子树，页面据此判断切换是否已经落定。
///
/// 只让页面读得到动画本身，不跟着动画逐帧重建：这是一个普通 [InheritedWidget]，
/// 动画值变化不会通知依赖方。
class TabTransition extends InheritedWidget {
  const TabTransition({
    super.key,
    required this.animation,
    required super.child,
  });

  final Animation<double> animation;

  /// 不在底栏里（二级页面、测试）时为假。
  static Animation<double>? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<TabTransition>()?.animation;

  /// 当前内容外面套着的全部切换动画。
  ///
  /// 底栏、页签与换周各有一层，内层不是唯一的等待对象：换栏时页签那一层停着，
  /// 但它上面的底栏正在滑，数据回填要等最外层走完。
  static List<Animation<double>> allOf(BuildContext context) {
    final found = <Animation<double>>[];
    context.visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is TabTransition) found.add(widget.animation);
      return true;
    });
    return found;
  }

  @override
  bool updateShouldNotify(TabTransition oldWidget) =>
      oldWidget.animation != animation;
}

/// 二级页面的统一路由过渡：新页淡入并从右侧推入一段距离，旧页不动。
///
/// 缩放类过渡要给整页做快照，也不符合整页只做透明度与位移的口径，这里只用
/// 透明度与位移（缩放只留给 [PressFeedback.scale] 的按下反馈）。推入取
/// [ZhixinMotion.page]，退回取 [ZhixinMotion.emphasized]：进入慢一档，退回不必等
/// 新页建立。
/// 系统要求减少动态效果时直接显示终态。
/// 在 `ThemeData.pageTransitionsTheme` 里配置一次，页面不再各写一套。
class ZhixinPageTransitionsBuilder extends PageTransitionsBuilder {
  const ZhixinPageTransitionsBuilder();

  /// 新页从右侧推入的距离，按像素给；按百分比给在平板上会变成大半屏。
  static const double distance = 24;

  @override
  Duration get transitionDuration => const ZhixinMotion().page;

  /// 退回比推入快一档：退出不必等新页建立，早一点回到上一页。
  @override
  Duration get reverseTransitionDuration => const ZhixinMotion().emphasized;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (context.reduceMotion) return child;
    const motion = ZhixinMotion();
    final reversing = animation.status == AnimationStatus.reverse;
    // 退场时位移按翻转后的整页曲线快速离场并柔和停稳，透明度用 exit 直接
    // 从 1 到 0 干脆淡出，避免 exit.flipped 在 1 -> 0 区间前慢后猛。
    final move = animation.drive(
      CurveTween(curve: reversing ? motion.slide.flipped : motion.slide),
    );
    final fade = animation.drive(
      CurveTween(curve: reversing ? motion.exit : motion.enter),
    );
    return AnimatedBuilder(
      animation: move,
      child: FadeTransition(
        opacity: fade,
        child: RepaintBoundary(child: child),
      ),
      builder: (context, child) => Transform.translate(
        offset: Offset((1 - move.value) * distance, 0),
        child: child,
      ),
    );
  }
}

/// 安卓二级页面的路由过渡：普通进退走淡入加右移，同时保留系统的预测性返回。
///
/// 手势进行中由 [PredictiveBackPageTransitionsBuilder] 跟着手指展示返回预览；
/// 点击按钮或程序进退时用 [ZhixinPageTransitionsBuilder] 的淡入加右移，不再走
/// 框架自带的整页平移：`CupertinoPageTransition` 每一帧都要给整页开透明度层并画
/// 边缘阴影，实测记录到讨论的推入 157 帧里触发 `Canvas::saveLayer` 1158 次，
/// 是这一场景光栅超预算帧的主要来源。推入与退回的时长同 [ZhixinPageTransitionsBuilder]，
/// 推入比退回慢一档。系统要求减少动态效果时直接显示终态，也
/// 不注册手势监听，返回手势仍然可以退出页面。
class ZhixinAndroidPageTransitionsBuilder extends PageTransitionsBuilder {
  const ZhixinAndroidPageTransitionsBuilder();

  static const _predictive = PredictiveBackPageTransitionsBuilder();
  static const _plain = ZhixinPageTransitionsBuilder();

  @override
  Duration get transitionDuration => const ZhixinMotion().page;

  /// 退回比推入快一档，与桌面走同一条过渡。
  @override
  Duration get reverseTransitionDuration => const ZhixinMotion().emphasized;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (context.reduceMotion) return child;
    final notifier = route.navigator?.userGestureInProgressNotifier;
    if (notifier == null) {
      return _buildTransition(
        route,
        context,
        animation,
        secondaryAnimation,
        child,
      );
    }
    // 始终保持 _predictive 挂载在同一树位，只在手势切换时交换动画输入，
    // 避免手势开始瞬间重建卸载手势监听器（外层页面已经带重绘边界）。
    return ValueListenableBuilder<bool>(
      valueListenable: notifier,
      child: child,
      builder: (context, _, content) => _buildTransition(
        route,
        context,
        animation,
        secondaryAnimation,
        content!,
      ),
    );
  }

  Widget _buildTransition<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final gestureActive = route.popGestureInProgress;
    // 手势期间预测性返回自己带跟手位移、圆角与返回预览，这一层淡入包装留在树里
    // 但按终态取，既不改视觉，也不在手势开始那一帧换掉预测性返回的树位。
    final plainAnimation = gestureActive ? kAlwaysCompleteAnimation : animation;
    final plainSecondary = gestureActive
        ? kAlwaysDismissedAnimation
        : secondaryAnimation;
    final predictive = _predictive.buildTransitions(
      route,
      context,
      gestureActive ? animation : kAlwaysCompleteAnimation,
      gestureActive ? secondaryAnimation : kAlwaysDismissedAnimation,
      child,
    );
    if (route.fullscreenDialog) {
      return CupertinoFullscreenDialogTransition(
        primaryRouteAnimation: plainAnimation,
        secondaryRouteAnimation: plainSecondary,
        linearTransition: false,
        child: predictive,
      );
    }
    // 普通推入与退出：新页淡入并右移 24 像素，旧页保持不动，没有边缘阴影与
    // 整页二次位移需要逐帧重绘。
    return _plain.buildTransitions(
      route,
      context,
      plainAnimation,
      plainSecondary,
      predictive,
    );
  }
}

/// 子组件首次出现、或 [trigger] 变化时淡入，并自下而上移动几个像素。
///
/// 只播放新内容的进入，不保留旧内容做淡出：旧内容里可能带着 GlobalKey
/// 或正在输入的状态，两份同时留在树里会冲突；内容替换本身已经足够说明
/// 发生了切换。[playOnInit] 为假时首次出现不播放，只在 [trigger] 变化时播放，
/// 用在页面常驻、但要提示“这一块换了”的地方。
class FadeIn extends StatefulWidget {
  const FadeIn({
    super.key,
    required this.child,
    this.trigger,
    this.playOnInit = true,
    this.rise = true,
  }) : _sliver = false;

  const FadeIn.sliver({
    super.key,
    required this.child,
    this.trigger,
    this.playOnInit = true,
  }) : rise = false,
       _sliver = true;

  final Widget child;
  final Object? trigger;
  final bool playOnInit;

  /// 为假时只淡入，不移动；用在居中的转圈与空态这类位置固定的内容。
  final bool rise;
  final bool _sliver;

  @override
  State<FadeIn> createState() => _FadeInState();
}

class _FadeInState extends State<FadeIn> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.playOnInit ? 0 : 1,
  );
  late final CurvedAnimation _fade = CurvedAnimation(
    parent: _controller,
    curve: const ZhixinMotion().enter,
  );
  late final CurvedAnimation _move = CurvedAnimation(
    parent: _controller,
    curve: const ZhixinMotion().move,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (widget.playOnInit) _play();
  }

  @override
  void didUpdateWidget(covariant FadeIn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trigger != widget.trigger) _play();
  }

  void _play() {
    const motion = ZhixinMotion();
    final duration = context.motionOf(motion.standard);
    if (duration == Duration.zero) {
      _controller.value = 1;
      return;
    }
    _controller.duration = duration;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _move.dispose();
    _fade.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const motion = ZhixinMotion();
    if (widget._sliver) {
      return SliverFadeTransition(opacity: _fade, sliver: widget.child);
    }
    // 位移只移动这一层；内容放在重绘边界里，动画期间不重画文字与卡片。
    final content = RepaintBoundary(child: widget.child);
    final fade = FadeTransition(opacity: _fade, child: content);
    if (!widget.rise) return fade;
    return AnimatedBuilder(
      animation: _move,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, (1 - _move.value) * motion.rise),
        child: child,
      ),
      child: fade,
    );
  }
}

/// 按钮上的文字换一种说法：新的说法淡入，按钮宽度平顺地跟到新文字的宽度。
///
/// 换说法只把新的那一份放进布局，旧的不留在树里：宽度按新的说法过渡过去，不会
/// 先撑到两者中较宽的那一个再缩回来，读屏与控件查找在切换途中也只看得到一份
/// 文字。系统要求减少动态效果时直接换字。
class AnimatedLabel extends StatelessWidget {
  const AnimatedLabel(
    this.text, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines = 1,
    this.alignment = Alignment.center,
  });

  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;

  /// 宽度变化时文字从哪一侧对齐：按钮里的文字居中，左边对齐的一组数据取
  /// [Alignment.centerLeft]，切换途中左缘不动。
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    const motion = ZhixinMotion();
    final label = Text(
      text,
      key: ValueKey(text),
      style: style,
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
    final duration = context.motionOf(motion.standard);
    if (duration == Duration.zero) return label;
    return AnimatedSize(
      duration: duration,
      curve: motion.move,
      alignment: alignment,
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: motion.enter,
        switchOutCurve: motion.exit,
        // 只说新的那一句：旧的说法不参与这一帧的布局，宽度随新的说法走。
        layoutBuilder: (current, previous) =>
            current ?? const SizedBox.shrink(),
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.2),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: label,
      ),
    );
  }
}

/// 可以展开与收起的一块内容：高度平滑变化，内容同时淡入淡出。
///
/// 收起时子组件会在动画结束后移出树，不再参与布局与语义；展开时重新建出来。
/// 用在“显示已完成”“显示全部计划”和首页读到活动之后插入的活动卡。
class ExpandReveal extends StatefulWidget {
  const ExpandReveal({
    super.key,
    required this.visible,
    required this.child,
    this.animateOnInit = false,
  }) : _sliver = false;

  const ExpandReveal.sliver({
    super.key,
    required this.visible,
    required this.child,
  }) : animateOnInit = false,
       _sliver = true;

  final bool visible;
  final Widget child;
  final bool _sliver;

  /// 为真时首次以展开状态出现也播放一次展开。
  final bool animateOnInit;

  @override
  State<ExpandReveal> createState() => _ExpandRevealState();
}

class _ExpandRevealState extends State<ExpandReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.visible && !widget.animateOnInit ? 1 : 0,
  );
  late final CurvedAnimation _height = CurvedAnimation(
    parent: _controller,
    curve: const ZhixinMotion().move,
    // CurvedAnimation 反向直接按 t(1 -> 0) 对 reverseCurve 求值；取 move.flipped
    // 让收起同样起步立刻响应、末尾柔和归零，避免前慢后猛地撞停。
    reverseCurve: const ZhixinMotion().move.flipped,
  );
  late final CurvedAnimation _fade = CurvedAnimation(
    parent: _controller,
    curve: const ZhixinMotion().enter,
    // 收起前 75%（t 从 1 到 0.25）就把透明度落到 0，避免文字在高度压缩到极窄时出现生硬裁剪。
    reverseCurve: Interval(0.25, 1, curve: const ZhixinMotion().enter.flipped),
  );
  bool _started = false;
  late bool _mounted = widget.visible;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.visible && _mounted) {
      setState(() => _mounted = false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (widget.visible && widget.animateOnInit) _run(true);
  }

  @override
  void didUpdateWidget(covariant ExpandReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) _run(widget.visible);
  }

  void _run(bool show) {
    const motion = ZhixinMotion();
    final duration = context.motionOf(motion.standard);
    if (show) _mounted = true;
    if (duration == Duration.zero) {
      _controller.value = show ? 1 : 0;
      if (!show) _mounted = false;
      return;
    }
    _controller.duration = duration;
    show ? _controller.forward() : _controller.reverse();
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatus);
    _fade.dispose();
    _height.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_mounted) {
      return widget._sliver
          ? const SliverToBoxAdapter()
          : const SizedBox.shrink();
    }
    if (widget._sliver) {
      // 每一行从正常高度开始布局，避免展开初期一次构建大量被压缩的行。
      return SliverFadeTransition(
        opacity: _fade,
        sliver: SliverIgnorePointer(
          ignoring: !widget.visible,
          sliver: widget.child,
        ),
      );
    }
    // 透明度放在高度裁切之内，直接包住尺寸固定的重绘边界，避免每帧随高度改动 OpacityLayer 边界。
    return IgnorePointer(
      ignoring: !widget.visible,
      child: SizeTransition(
        sizeFactor: _height,
        // 与原来的 Align(topCenter) 一致：收起时内容贴着上边被裁掉。
        alignment: Alignment.topCenter,
        child: FadeTransition(
          opacity: _fade,
          child: RepaintBoundary(child: widget.child),
        ),
      ),
    );
  }
}

/// 按下反馈：手指落下后换一层按下态，抬起、取消或拖动超过系统阈值时撤回。
///
/// 三种画法共用一个指针跟踪与同一条节奏，调用方按控件大小与语义挑一种：
/// - [PressFeedback.scale]：按下时收缩，用于按钮、页签、玻璃底座与图片缩略图；
/// - [PressFeedback.tint]：按下时铺一层底色，用于列表行、日期格、整行开关与底栏；
/// - [PressFeedback.dim]：按下时压暗，用于文字链这类缩放与底色都不合适的入口。
///
/// 收缩的节奏与 Forui 控件一致，参数取自 [ZhixinMotion]：手指落下后前 40% 保持
/// 原尺寸，给页面的滚动与长按识别留出时间，之后按 [ZhixinMotion.pressCurve] 收起，
/// 松手用 [ZhixinMotion.flex] 回弹，末尾带约 2% 的过冲。底色与压暗在落指第 0 帧
/// 就换上去，不必等手势竞技场判定。三种画法都不改布局，按下期间相邻元素与排版
/// 不动；拖动超过系统阈值时立即撤回，从这一项起滚动页面或者横向划动都不会让它
/// 一直停在按下态。不能点的位置传 [enabled] 为假，按下去不变。系统要求减少动态
/// 效果时直接到终态。
///
/// 列表行尾的按钮、开关这类独立子交互控件外面套了 [SuppressRowHighlight] 时，
/// 按下它们不该点亮整行；包住整行的组件传 [suppressible] 为真，本控件会提供
/// [RowHighlightScope] 并在收到抑制时撤回自己的按下态。
class PressFeedback extends StatefulWidget {
  /// 玻璃按钮按下时以中心为轴放大，松开后平稳缩回。
  const PressFeedback.glass({
    Key? key,
    required Widget child,
    bool enabled = true,
  }) : this._(
         key: key,
         child: child,
         enabled: enabled,
         scale: ZhixinGlassTokens.pressScale,
         glass: true,
       );

  /// 按下时收缩。倍率只有两档：默认取 [ZhixinMotion.pressScale]，图形不超过 32
  /// 见方的控件传 [small]，取 [ZhixinMotion.pressScaleSmall]。
  const PressFeedback.scale({
    Key? key,
    required Widget child,
    bool enabled = true,
    bool small = false,
    bool suppressible = false,
  }) : this._(
         key: key,
         child: child,
         enabled: enabled,
         scale: small ? ZhixinMotion.pressScaleSmall : ZhixinMotion.pressScale,
         suppressible: suppressible,
       );

  /// 按下时在内容下面铺一层 [color]，形状由 [shape] 与 [borderRadius] 决定。
  ///
  /// [selected] 为真时这层底色常驻，用于选中与按下本来就用同一个圆底的控件，
  /// 例如日历的日期格：手指落下就换上选中色，松手选中时不换层也不再叠一层，
  /// 颜色不会在按下与选中之间跳一次。
  ///
  /// 传 [foreground] 时，按下或选中期间子树文字的默认颜色也换成它，与底色用
  /// 同一套节奏：落指第 0 帧一起换上去，松手后一起退回，选中的底色与数字不会
  /// 一前一后变色。
  const PressFeedback.tint({
    Key? key,
    required Widget child,
    required Color color,
    bool enabled = true,
    bool selected = false,
    Color? foreground,
    BoxShape shape = BoxShape.rectangle,
    BorderRadius? borderRadius,
    bool suppressible = false,
  }) : this._(
         key: key,
         child: child,
         tint: color,
         enabled: enabled,
         selected: selected,
         foreground: foreground,
         shape: shape,
         borderRadius: borderRadius,
         suppressible: suppressible,
       );

  /// 按下时把内容压到 [opacity]，用于缩放会显得别扭的文字入口。
  const PressFeedback.dim({
    Key? key,
    required Widget child,
    bool enabled = true,
    double opacity = 0.6,
    bool suppressible = false,
  }) : this._(
         key: key,
         child: child,
         dim: opacity,
         enabled: enabled,
         suppressible: suppressible,
       );

  const PressFeedback._({
    super.key,
    required this.child,
    this.enabled = true,
    this.selected = false,
    this.suppressible = false,
    this.glass = false,
    this.scale,
    this.tint,
    this.dim,
    this.foreground,
    this.shape = BoxShape.rectangle,
    this.borderRadius,
  });

  final Widget child;

  /// 为假时忽略按下，按下去不换状态。
  final bool enabled;

  /// 为真时 [tint] 常驻：控件已经选中时也铺这一层，按下与选中共用同一层。
  final bool selected;

  /// 为真时给子树提供 [RowHighlightScope]，行尾独立控件按下时不点亮本组件。
  final bool suppressible;

  final bool glass;

  /// 按下时的缩放倍率；为空表示不缩放。
  final double? scale;

  /// 按下时铺在内容下面的底色；为空表示不铺底色。
  final Color? tint;

  /// 按下或选中时子树文字的默认颜色；为空时文字颜色不变。
  final Color? foreground;

  /// 按下时内容的透明度；为空表示不压暗。
  final double? dim;

  /// 底色形状，圆形用于日期格这类圆底控件。
  final BoxShape shape;

  /// 底色圆角；[shape] 为矩形时生效。
  final BorderRadius? borderRadius;

  @override
  State<PressFeedback> createState() => _PressFeedbackState();
}

class _PressFeedbackState extends State<PressFeedback>
    with SingleTickerProviderStateMixin {
  /// 正在按下的那一根手指；松开或取消之前不再接受第二根，避免多指把状态来回切换。
  int? _pointer;

  /// 手指落下的位置；移动超过系统阈值之后撤回这一次的按下态。
  Offset? _down;

  /// 子树里的独立控件登记过的指针；这一根手指不再点亮本组件。
  int? _suppressed;

  bool _pressed = false;

  /// 系统要求减少动态效果时为真：按下与松开直接到终态。
  bool _reduceMotion = false;

  // 仅缩放变体需要 ticker 与动画控制器；tint/dim 保持为空，避免无谓创建与销毁。
  AnimationController? _controller;
  CurvedAnimation? _curve;
  Animation<double>? _scaleValue;

  bool get _scales => widget.scale != null;
  bool get _tints => widget.tint != null;
  bool get _dims => widget.dim != null;

  AnimationController _ensureScaleController() {
    final existing = _controller;
    if (existing != null) return existing;
    const motion = ZhixinMotion();
    final controller = AnimationController(
      vsync: this,
      duration: motion.pressDown,
      reverseDuration: motion.pressUp,
    );
    final curve = CurvedAnimation(
      parent: controller,
      curve: motion.pressCurve,
      reverseCurve: motion.flex,
    );
    _controller = controller;
    _curve = curve;
    _scaleValue = Tween<double>(
      begin: 1,
      end: widget.scale ?? 1,
    ).animate(widget.glass ? controller : curve);
    return controller;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = context.reduceMotion;
  }

  void _onDown(PointerDownEvent event) {
    if (!widget.enabled || _pointer != null) return;
    if (_suppressed == event.pointer) {
      _suppressed = null;
      return;
    }
    _pointer = event.pointer;
    _down = event.position;
    _setPressed(true);
  }

  void _onMove(PointerMoveEvent event) {
    final down = _down;
    if (event.pointer != _pointer || down == null) return;
    // 超过系统阈值说明这一下是滚动或者划动：这次按下的状态撤回，到抬起之前不再点亮。
    if ((event.position - down).distance > kTouchSlop) _clear();
  }

  void _onUp(PointerEvent event) {
    if (_suppressed == event.pointer) _suppressed = null;
    if (event.pointer != _pointer) return;
    _clear();
  }

  void _clear() {
    _pointer = null;
    _down = null;
    _setPressed(false);
  }

  /// 子树里的独立控件按下了：这一根手指不点亮本组件。
  void _suppress(int pointer) {
    _suppressed = pointer;
    if (_pointer == pointer) _clear();
  }

  void _setPressed(bool pressed) {
    if (_pressed == pressed) return;
    _pressed = pressed;
    if (_tints || _dims) setState(() {});
    if (!_scales) return;
    final controller = _ensureScaleController();
    if (_reduceMotion) {
      controller.value = pressed ? 1 : 0;
    } else if (widget.glass) {
      const motion = ZhixinMotion();
      controller.animateTo(
        pressed ? 1 : 0,
        duration: pressed ? motion.glassRise : motion.glassSettle,
        curve: pressed ? Curves.easeOut : motion.glassSettleCurve,
      );
    } else if (pressed) {
      controller.forward();
    } else {
      controller.reverse();
    }
  }

  @override
  void didUpdateWidget(covariant PressFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_scales &&
        _controller != null &&
        (oldWidget.scale != widget.scale || oldWidget.glass != widget.glass)) {
      _scaleValue = Tween<double>(
        begin: 1,
        end: widget.scale ?? 1,
      ).animate(widget.glass ? _controller! : _curve!);
    }
    // 按下期间这一项不再能点：不再有动作，立刻回位。
    if (oldWidget.enabled && !widget.enabled && _pointer != null) _clear();
  }

  @override
  void dispose() {
    _curve?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const motion = ZhixinMotion();
    final reduceMotion = context.reduceMotion;
    Widget content = widget.child;
    if (_dims) {
      final opacity = _pressed ? widget.dim! : 1.0;
      content = reduceMotion
          ? Opacity(opacity: opacity, child: content)
          : AnimatedOpacity(
              opacity: opacity,
              duration: _pressed
                  ? Duration.zero
                  : context.motionOf(motion.fast),
              child: content,
            );
    }
    if (_tints) {
      final release = _pressed
          ? Duration.zero
          : context.motionOf(motion.pressRelease);
      Widget body = content;
      final foreground = widget.foreground;
      if (foreground != null) {
        final base = DefaultTextStyle.of(context).style;
        final textStyle = base.copyWith(
          color: _pressed || widget.selected ? foreground : base.color,
        );
        body = reduceMotion
            ? DefaultTextStyle(style: textStyle, child: content)
            : AnimatedDefaultTextStyle(
                duration: release,
                style: textStyle,
                child: content,
              );
      }
      final decoration = BoxDecoration(
        color: _pressed || widget.selected ? widget.tint : Colors.transparent,
        shape: widget.shape,
        borderRadius: widget.shape == BoxShape.rectangle
            ? widget.borderRadius
            : null,
      );
      content = reduceMotion
          ? DecoratedBox(decoration: decoration, child: body)
          : AnimatedContainer(
              duration: release,
              decoration: decoration,
              child: body,
            );
    }
    if (_scales) {
      _ensureScaleController();
      content = ScaleTransition(scale: _scaleValue!, child: content);
    }
    if (widget.suppressible) {
      content = RowHighlightScope(onSuppress: _suppress, child: content);
    }
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onUp,
      onPointerCancel: _onUp,
      child: content,
    );
  }
}

import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoFullscreenDialogTransition;
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/physics.dart'
    show SpringDescription, SpringSimulation, Tolerance;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// 基于物理弹簧模型的缓动曲线，参考 iOS 临界阻尼调校：
/// 起步干脆跟手，收尾自然落定，零过冲、不做反复弹跳。
class ZhixinSpringCurve extends Curve {
  ZhixinSpringCurve({
    double mass = 1.0,
    double stiffness = 503.551,
    double damping = 44.8799,
    double? durationSeconds,
  }) : _simulation = SpringSimulation(
         SpringDescription(mass: mass, stiffness: stiffness, damping: damping),
         0.0,
         1.0,
         0.0,
       ) {
    final seconds = durationSeconds ?? _solveSettleSeconds(_simulation);
    _durationSeconds = seconds > 0 ? seconds : 0.42;
    final end = _simulation.x(_durationSeconds);
    _endValue = end.abs() < 1e-6 ? 1.0 : end;
  }

  final SpringSimulation _simulation;
  late final double _durationSeconds;
  late final double _endValue;

  /// 把归一化进度 `t ∈ [0, 1]` 映射到物理弹簧真实收敛时间，
  /// 避免直接按 1 秒采样导致前半程急冲、后半程长时间静止。
  static double _solveSettleSeconds(SpringSimulation simulation) {
    const step = 0.01;
    for (var t = step; t <= 4.0; t += step) {
      if ((1.0 - simulation.x(t)).abs() <= 0.002 &&
          simulation.dx(t).abs() <= 0.05) {
        return t;
      }
    }
    return 0.42;
  }

  @override
  double transformInternal(double t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    return _simulation.x(t * _durationSeconds) / _endValue;
  }
}

/// 动效的几档时长与曲线；页面与公共组件只从这里取，不再各写一套数字。
///
/// 动效只用来说明“内容换了”“这一块展开了”“选中项移到了这里”“这一下按到了”，
/// 不做装饰：按下反馈带约 2% 的过冲回弹（[flex]），其余位移不超过 24 像素，
/// 不循环；缩放用于控件的按下反馈，只改绘制，不改版面。系统打开“减少动态效果”
/// 时，[ZhixinMotionContext.motionOf]
/// 把时长归零，界面直接到终态。
class ZhixinMotion {
  const ZhixinMotion();

  static const SpringDescription _snappySpring = SpringDescription(
    mass: 1.0,
    stiffness: 503.551,
    damping: 44.8799,
  );

  static const SpringDescription _gentleSpring = SpringDescription(
    mass: 1.0,
    stiffness: 280.0,
    damping: 33.4665,
  );

  /// 柔性反馈用的弹簧：阻尼比约 0.78，按下收起、松手回弹，末尾过冲约 2% 后
  /// 落定，接近 ColorOS 17 的柔性反馈手感，只用于按下与选中这类短反馈，
  /// 整页位移与面板展开仍用零过冲的曲线。
  static const SpringDescription _flexSpring = SpringDescription(
    mass: 1.0,
    stiffness: 700.0,
    damping: 41.3,
  );

  /// 轻快临界阻尼弹簧曲线（参考 iOS 分段控件参数）：零过冲，起步利落、收尾紧凑，
  /// 适合分段滑块、底栏选中反馈与菜单弹出。
  static final Curve _springSnappy = ZhixinSpringCurve(
    mass: _snappySpring.mass,
    stiffness: _snappySpring.stiffness,
    damping: _snappySpring.damping,
    durationSeconds: 0.412,
  );

  /// 柔和临界阻尼弹簧曲线：零过冲且减速尾段更长，适合面板与底层页面过渡。
  static final Curve _springGentle = ZhixinSpringCurve(
    mass: _gentleSpring.mass,
    stiffness: _gentleSpring.stiffness,
    damping: _gentleSpring.damping,
    durationSeconds: 0.420,
  );

  /// 柔性反馈曲线：过冲约 2%，用于按下与选中这类短反馈。
  static final Curve _flex = ZhixinSpringCurve(
    mass: _flexSpring.mass,
    stiffness: _flexSpring.stiffness,
    damping: _flexSpring.damping,
    durationSeconds: 0.460,
  );

  /// 按下、描边、选中色这类控件自身的状态变化。
  Duration get fast => const Duration(milliseconds: 120);

  /// 分段滑块、内容淡入、展开收起。
  Duration get standard => const Duration(milliseconds: 200);

  /// 整栏切换这类一次换掉大半屏的变化。
  Duration get emphasized => const Duration(milliseconds: 260);

  /// 二级页面的推入：比 [emphasized] 多约两成，整页淡入与右移的收尾更缓，
  /// 打开一页不再像跳过去。退回仍用 [emphasized]，退出比进入快一档。
  Duration get page => const Duration(milliseconds: 320);

  /// 弹簧微交互的默认时长：让物理曲线完整走完落位。
  Duration get spring => const Duration(milliseconds: 320);

  /// 生成中的三点提示走完一轮的时长；它只在生成期间循环。
  Duration get streaming => const Duration(milliseconds: 900);

  /// 位置与尺寸变化：起步利落、收尾绵长柔和，停下时不过冲。
  Curve get move => const Cubic(0.22, 1.0, 0.36, 1.0);

  /// 整栏或整页的程序触发滑动（参考 iOS 16.3 逐帧拟合曲线）：
  /// 前段有极短微起势避免首帧突跳，中段快速切过、尾段平滑落定。
  Curve get slide => Curves.fastEaseInToSlowEaseOut;

  /// 跟手拖拽松手后的惯性收尾：无起势卡顿，紧接松手初速度快速减速落位。
  Curve get release => Curves.fastLinearToSlowEaseIn;

  /// 轻快物理弹簧（零过冲）：用于分段滑块、页签切栏与选中微反馈。
  Curve get springSnappy => _springSnappy;

  /// 轻快临界阻尼弹簧的物理参数：用于跟手松手惯性与可打断物理模拟。
  SpringDescription get springSnappyDescription => _snappySpring;

  /// 柔和物理弹簧（零过冲）：用于面板与底层缩放过渡。
  Curve get springGentle => _springGentle;

  /// 柔和临界阻尼弹簧的物理参数。
  SpringDescription get springGentleDescription => _gentleSpring;

  /// 柔性反馈弹簧曲线：按下收起、松手回弹，末尾轻微过冲；用在按钮、列表行、
  /// 底栏与分段控件的短反馈上。
  Curve get flex => _flex;

  /// 柔性反馈的物理参数：可打断的选中落位也用它。
  SpringDescription get flexSpringDescription => _flexSpring;

  /// 柔性反馈的默认时长：让弹簧完整走完一次回弹。
  Duration get flexDuration => const Duration(milliseconds: 180);

  /// 按下反馈的收起时长：手指落下后前 40%（约 52 毫秒）保持原尺寸，给页面的滚动
  /// 与长按识别留出时间，之后按 [pressCurve] 收起。Forui 控件与
  /// [PressFeedback.scale] 都取这一档，一次按下在任何组件上都是同一种节奏。
  Duration get pressDown => const Duration(milliseconds: 130);

  /// 按下反馈的松手回弹时长，与 [pressDown] 用同一条 [flex] 弹簧。
  Duration get pressUp => const Duration(milliseconds: 140);

  /// 按下收起的曲线：前 40% 保持原尺寸，之后按 [flex] 弹簧收起，末尾带约 2% 的
  /// 过冲；松手时反向走同一条弹簧，回弹同样可打断。
  Curve get pressCurve => Interval(0.4, 1, curve: flex);

  /// 按下底色的退场时长：抬起或拖动撤回之后，底色用这一档淡出，与 Forui 控件的
  /// 按下态退场同一时长。
  Duration get pressRelease => const Duration(milliseconds: 60);

  /// 内容进入：透明度更快建立可读性，末尾平稳落定。
  Curve get enter => const Cubic(0.0, 0.0, 0.2, 1.0);

  /// 内容退出与淡出：起步干脆、加速离场，不拖泥带水。
  Curve get exit => const Cubic(0.4, 0.0, 1.0, 1.0);

  /// 新内容进入时自下而上移动的距离。
  double get rise => 6;
}

extension ZhixinMotionContext on BuildContext {
  /// 系统要求减少动态效果时为真；测试与无障碍设置都从这里读。
  ///
  /// 安卓“移除动画”对应 `disableAnimations`，iOS“减弱动态效果”对应
  /// `reduceMotion`，两项任一开启都应跳过过渡动画。
  bool get reduceMotion =>
      (MediaQuery.maybeDisableAnimationsOf(this) ?? false) ||
      (MediaQuery.maybeReduceMotionOf(this) ?? false);

  /// 系统要求减少动态效果或高对比度时为真；毛玻璃控件据此退回实色。
  ///
  /// Flutter 的 `AccessibilityFeatures` 暂未单独暴露 iOS 的“降低透明度”，
  /// 目前以 `reduceMotion` 与 `highContrast`（iOS“增强对比度”）作为兜底；
  /// 后续接入原生 iOS 工程后再补充 `UIAccessibility.isReduceTransparencyEnabled`。
  bool get reduceTransparency =>
      reduceMotion || MediaQuery.highContrastOf(this);

  /// 按“减少动态效果”换算后的时长：打开时为零，否则原样返回。
  Duration motionOf(Duration duration) =>
      reduceMotion ? Duration.zero : duration;

  /// 过渡结束后再回填：读取可以立刻发起，结果要等路由与底栏动画结束后再
  /// 交给界面。
  ///
  /// 先等过当前这一帧再判断：切栏动画在状态变化之后的下一帧才开始，直接读
  /// 状态会读到“已经结束”，回填于是又落进动画里。读不到过渡时不多等。
  /// 祖先要在这一帧之内取好：等完这一帧，这块内容可能已经卸载。
  Future<void> afterTransition() async {
    final route = ModalRoute.of(this)?.animation;
    final tabs = TabTransition.allOf(this);
    await SchedulerBinding.instance.endOfFrame;
    final pending = <Animation<double>>[
      ?_running(route),
      for (final tab in tabs) ?_running(tab),
    ];
    if (pending.isEmpty) return;
    await Future.wait(pending.map(_settled));
  }

  /// 正在推进中的动画；已完成或已收起的不算，避免误等一个不会再走的动画。
  static Animation<double>? _running(Animation<double>? animation) {
    if (animation == null) return null;
    final status = animation.status;
    if (status == AnimationStatus.forward ||
        status == AnimationStatus.reverse) {
      return animation;
    }
    return null;
  }

  /// 等一段动画走到终态；动画被 TickerMode 停住时也照样等它回到终态。
  static Future<void> _settled(Animation<double> animation) {
    if (animation.status == AnimationStatus.completed ||
        animation.status == AnimationStatus.dismissed) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    late final AnimationStatusListener listener;
    listener = (status) {
      if (status != AnimationStatus.completed &&
          status != AnimationStatus.dismissed) {
        return;
      }
      animation.removeStatusListener(listener);
      if (!completer.isCompleted) completer.complete();
    };
    animation.addStatusListener(listener);
    return completer.future;
  }
}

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
    // 高度用框架自带的 SizeTransition，透明度用 FadeTransition：两者都
    // 只改合成与布局，不逐帧重建或重画内容；内容再包一层重绘边界。
    return IgnorePointer(
      ignoring: !widget.visible,
      child: FadeTransition(
        opacity: _fade,
        child: SizeTransition(
          sizeFactor: _height,
          // 与原来的 Align(topCenter) 一致：收起时内容贴着上边被裁掉。
          alignment: Alignment.topCenter,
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
  /// 按下时收缩到 [scale]；默认 0.95，再小就会让邻近的图标与文字明显错位。
  const PressFeedback.scale({
    Key? key,
    required Widget child,
    bool enabled = true,
    double scale = 0.95,
    bool suppressible = false,
  }) : this._(
         key: key,
         child: child,
         enabled: enabled,
         scale: scale,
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

  /// 按下时的收缩倍率；为空表示不缩放。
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

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const ZhixinMotion().pressDown,
    reverseDuration: const ZhixinMotion().pressUp,
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: const ZhixinMotion().pressCurve,
    reverseCurve: const ZhixinMotion().flex,
  );
  late Animation<double> _scaleValue = Tween<double>(
    begin: 1,
    end: widget.scale ?? 1,
  ).animate(_curve);

  bool get _scales => widget.scale != null;
  bool get _tints => widget.tint != null;
  bool get _dims => widget.dim != null;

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
    if (_reduceMotion) {
      _controller.value = pressed ? 1 : 0;
    } else if (pressed) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void didUpdateWidget(covariant PressFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scale != widget.scale) {
      _scaleValue = Tween<double>(
        begin: 1,
        end: widget.scale ?? 1,
      ).animate(_curve);
    }
    // 按下期间这一项不再能点：不再有动作，立刻回位。
    if (oldWidget.enabled && !widget.enabled && _pointer != null) _clear();
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const motion = ZhixinMotion();
    Widget content = widget.child;
    if (_dims) {
      content = AnimatedOpacity(
        opacity: _pressed ? widget.dim! : 1,
        duration: _pressed ? Duration.zero : context.motionOf(motion.fast),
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
        body = AnimatedDefaultTextStyle(
          duration: release,
          style: base.copyWith(
            color: _pressed || widget.selected ? foreground : base.color,
          ),
          child: content,
        );
      }
      content = AnimatedContainer(
        duration: release,
        decoration: BoxDecoration(
          color: _pressed || widget.selected ? widget.tint : Colors.transparent,
          shape: widget.shape,
          borderRadius: widget.shape == BoxShape.rectangle
              ? widget.borderRadius
              : null,
        ),
        child: body,
      );
    }
    if (_scales) content = ScaleTransition(scale: _scaleValue, child: content);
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
  /// 拖动不走 [_controller]：页位置每帧由 `setState` 改 [_dragPosition]，落位走弹簧时
  /// 才把进度放进控制器。滑动层内部的 `AnimatedBuilder` 只听控制器，光靠它刷新在
  /// 拖动期间会停在首帧，所以这一路要单独作为通知源。
  final _DragTicks _dragTicks = _DragTicks();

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
      setState(() {});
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
    setState(() {});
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
    setState(() => _dragPosition = next);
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

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    _dpr = dpr;
    final stack = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        _pageWidth = width;
        if (_slidingLayers case final cached?
            when _slidingLayersWidth == width &&
                identical(_slidingLayersChildren, widget.children)) {
          return cached;
        }
        _slidingLayersWidth = width;
        _slidingLayersChildren = widget.children;
        return _slidingLayers = AnimatedBuilder(
          animation: Listenable.merge([_controller, _dragTicks]),
          builder: (context, _) {
            final parentBackdropKey = BackdropGroup.of(context)?.backdropKey;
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
            final layers = <Widget>[];
            for (var i = 0; i < widget.children.length; i++) {
              layers.add(
                _layerFor(
                  i,
                  pair: pair,
                  position: position,
                  sliding: sliding,
                  parentBackdropKey: parentBackdropKey,
                ),
              );
            }
            if (_layerCache.length > widget.children.length) {
              _layerCache.removeRange(
                widget.children.length,
                _layerCache.length,
              );
            }
            return Stack(fit: StackFit.expand, children: layers);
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
        identical(cached.dragTicks, _dragTicks) &&
        identical(cached.dxAt, _dxAt)) {
      return cached;
    }
    final layer = _TabLayer(
      active: active,
      visible: visible,
      index: i,
      backdropKey: backdropKey,
      animation: _controller,
      dragTicks: _dragTicks,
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

class _TabLayer extends StatelessWidget {
  const _TabLayer({
    required this.active,
    required this.visible,
    required this.index,
    required this.backdropKey,
    required this.animation,
    required this.dragTicks,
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

  /// 拖动时页位置变化的通知源：拖动只改状态、不动 [animation]，要靠它再刷新一次。
  final Listenable dragTicks;

  /// 本栏逐帧的水平位移，正数向右；由宿主按当下状态现算。
  final double Function(int index) dxAt;

  final Widget child;

  @override
  Widget build(BuildContext context) => _TabStage(
    visible: visible,
    // 滑出的那一栏还在画面上，但它已经不是当前页：控件查找、读屏与测试按
    // 原来的口径只看得到当前栏。
    onstage: active,
    // 底栏几栏与页内页签都常驻在同一个路由子树里，不同栏可能给出同名 Hero
    // 标签（“继续上次”的卡片与记录列表里的同一条记录都指向同一个学习页）。
    // 共享元素只在当前可见的一栏参与转场，隐藏栏的标签不进入这一层的 Hero
    // 查找，从任一栏推入的页面都能与可见栏正确配对。
    child: HeroMode(
      enabled: active,
      child: ExcludeFocus(
        excluding: !active,
        child: TickerMode(
          enabled: active,
          child: PrimaryScrollScope(
            active: active,
            child: AnimatedBuilder(
              animation: Listenable.merge([animation, dragTicks]),
              // 子树放进重绘边界：动画期间每帧只移动这一层，不重画页面内容。
              // 上面那一串包裹层都不随动画变化，放在 builder 的 child 里只建
              // 一次；每帧新建的只有一个 Transform。
              child: RepaintBoundary(
                child: BackdropGroup(
                  backdropKey: backdropKey,
                  child: TabTransition(animation: animation, child: child),
                ),
              ),
              builder: (context, child) => Transform.translate(
                offset: Offset(dxAt(index), 0),
                child: child,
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

/// 同一块位置换了内容时按先后次序左右滑动：新的从对应一侧进来，旧的出去。
///
/// 换周这类内容由数据决定、不是常驻页面的切换用它：[identity] 变了才播，
/// [order] 变大表示新的在右边。旧内容在新内容播完之前留在树上继续绘制，播完
/// 再回收；期间它不参与控件查找、读屏与焦点，控件查找只看得到新内容。
///
/// 新旧两块同时在树上，内容里如果有共享的 [GlobalKey] 会在这一段时间里冲突，
/// 这类内容不要用它；每份内容各建各的 key 的，不受影响。
class SlideSwap extends StatefulWidget {
  const SlideSwap({
    super.key,
    required this.identity,
    required this.order,
    required this.child,
  });

  /// 内容的身份；同一个身份重建不播放。
  final Object identity;

  /// 新旧内容的次序，只用来判断方向。
  final num order;

  final Widget child;

  @override
  State<SlideSwap> createState() => _SlideSwapState();
}

class _SlideSwapState extends State<SlideSwap>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 1,
  )..addStatusListener(_settle);

  /// 正在滑出的旧内容；不在切换途中时为空。
  Widget? _previous;
  Object? _previousIdentity;

  /// 新内容进入的方向：正数从右侧进入（次序变大），负数从左侧进入。
  double _direction = 1;

  void _settle(AnimationStatus status) {
    if (status != AnimationStatus.completed || _previous == null) return;
    setState(() {
      _previous = null;
      _previousIdentity = null;
    });
  }

  @override
  void didUpdateWidget(covariant SlideSwap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity == widget.identity) return;
    _direction = widget.order >= oldWidget.order ? 1 : -1;
    final duration = context.motionOf(const ZhixinMotion().emphasized);
    if (duration == Duration.zero) {
      _previous = null;
      _previousIdentity = null;
      _controller.value = 1;
      return;
    }
    _previous = oldWidget.child;
    _previousIdentity = oldWidget.identity;
    _controller.duration = duration;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = const ZhixinMotion().slide;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final leaving = _previous;
            final moving = leaving != null && _controller.value < 1;
            final t = curve.transform(_controller.value);
            return ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // 两块走同一层结构，只差身份与位移：换内容时旧的那块按 key
                  // 原样留在树上继续画，不重新挂载，订阅与滚动位置都不重来。
                  if (moving)
                    _layer(
                      identity: _previousIdentity!,
                      onstage: false,
                      dx: _snapToPixel(-t * width * _direction, dpr),
                      child: leaving,
                    ),
                  _layer(
                    identity: widget.identity,
                    onstage: true,
                    dx: _snapToPixel(
                      (moving ? 1 - t : 0) * width * _direction,
                      dpr,
                    ),
                    child: widget.child,
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _layer({
    required Object identity,
    required bool onstage,
    required double dx,
    required Widget child,
  }) => KeyedSubtree(
    key: ValueKey(identity),
    child: _TabStage(
      visible: true,
      onstage: onstage,
      child: ExcludeFocus(
        excluding: !onstage,
        child: Transform.translate(
          offset: Offset(dx, 0),
          child: RepaintBoundary(
            child: TabTransition(animation: _controller, child: child),
          ),
        ),
      ),
    ),
  );
}

/// 将位移对齐到物理像素网格，减少横滑期间文字笔画与卡片边缘的亚像素闪烁。
double _snapToPixel(double value, double devicePixelRatio) =>
    devicePixelRatio > 0
    ? (value * devicePixelRatio).roundToDouble() / devicePixelRatio
    : value;

/// 将列表行的即时按下高亮抑制回调传给行尾按钮、开关等独立子交互控件。
///
/// 点击行尾菜单、开关或独立按钮时，由子控件在落指阶段先登记本次指针编号，
/// 祖先列表行收到同一指针的落指事件后跳过整行高亮。
class RowHighlightScope extends InheritedWidget {
  const RowHighlightScope({
    required this.onSuppress,
    required super.child,
    super.key,
  });

  final ValueChanged<int> onSuppress;

  static void suppress(BuildContext context, int pointer) {
    context.getInheritedWidgetOfExactType<RowHighlightScope>()?.onSuppress(
      pointer,
    );
  }

  @override
  bool updateShouldNotify(RowHighlightScope oldWidget) =>
      onSuppress != oldWidget.onSuppress;
}

/// 包裹列表行内的独立交互控件（如图标按钮、开关与行内操作按钮），按下它时不
/// 触发外层整行的按下高亮。
class SuppressRowHighlight extends StatelessWidget {
  const SuppressRowHighlight({
    required this.child,
    this.enabled = true,
    super.key,
  });

  final Widget child;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) =>
          RowHighlightScope.suppress(context, event.pointer),
      child: child,
    );
  }
}

/// 跨页共享元素转场（Hero）的统一标签命名空间，避免常驻多栏页面之间发生 tag 冲突。
abstract final class ZhixinHeroTags {
  static String image(String path) => 'zhixin-hero-image:$path';

  static String materialTitle(String materialId) =>
      'zhixin-hero-material:$materialId';

  static String continueEntry(String id) => 'zhixin-hero-continue:$id';
}

/// 遵循知新动效规范的共享元素转场容器：
/// - 开启 [transitionOnUserGestures]，让 iOS 边缘右滑返回时共享元素能跟手还原；
/// - 飞行期间自动用透明 [Material] 包裹，避免文本元素丢失默认文字样式；
/// - 开启系统“减少动态效果”时直接返回 [child]，不做跨页飞行过渡。
class ZhixinHero extends StatelessWidget {
  const ZhixinHero({required this.tag, required this.child, super.key});

  final Object tag;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (context.reduceMotion) return child;
    return Hero(
      tag: tag,
      transitionOnUserGestures: true,
      flightShuttleBuilder:
          (
            flightContext,
            animation,
            flightDirection,
            fromHeroContext,
            toHeroContext,
          ) {
            final target = flightDirection == HeroFlightDirection.push
                ? toHeroContext.widget
                : fromHeroContext.widget;
            return Material(
              type: MaterialType.transparency,
              child: (target as Hero).child,
            );
          },
      child: child,
    );
  }
}

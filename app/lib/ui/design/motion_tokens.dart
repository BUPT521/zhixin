part of 'motion.dart';

// 动效令牌、弹簧曲线与 BuildContext 上的动效读取。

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

  /// 弹簧走到落定所用的时间：调用方的动画时长取这个值，曲线才是完整的一次。
  Duration get settleDuration =>
      Duration(microseconds: (_durationSeconds * 1e6).round());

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

  /// 弹出菜单与下拉“从按钮里鼓出来”的弹簧：阻尼比约 0.72，放大过冲约 3%，约
  /// 0.35 秒落定。苹果的菜单是从按下的那枚按钮里弹开的气泡，不是原地淡入，
  /// 带一点过冲才读得出“弹开”。
  static const SpringDescription _popoverSpring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 29.5,
  );

  static final ZhixinSpringCurve _popoverPop = ZhixinSpringCurve(
    mass: _popoverSpring.mass,
    stiffness: _popoverSpring.stiffness,
    damping: _popoverSpring.damping,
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

  /// 加载指示的最短显示时长。
  ///
  /// 一次读库或一次同步往往只要几十毫秒，指示出现即消失，读起来是画面闪了
  /// 一下，而不是“这里已经好了一次”。凡是只在等待期间出现的指示，出现之后
  /// 至少停这一档，不跟着操作结束立刻收起（ADR-0164）。
  Duration get loadingHold => const Duration(milliseconds: 400);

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
  /// 分段控件的短反馈上。
  Curve get flex => _flex;

  /// 弹出菜单展开的曲线，见 [_popoverSpring]；时长取 [popoverPopDuration]。
  Curve get popoverPop => _popoverPop;

  /// 弹出菜单展开的时长：弹簧落定所需的时间。
  Duration get popoverPopDuration => _popoverPop.settleDuration;

  /// 柔性反馈的默认时长：让弹簧完整走完一次回弹。
  Duration get flexDuration => const Duration(milliseconds: 180);

  /// 按下反馈的收起时长：手指落下后前 40%（约 52 毫秒）保持原尺寸，给页面的滚动
  /// 与长按识别留出时间，之后按 [pressCurve] 收起。Forui 控件与
  /// [PressFeedback.scale] 都取这一档，一次按下在任何组件上都是同一种节奏。
  Duration get pressDown => const Duration(milliseconds: 130);

  /// 按下收缩的默认倍率：按钮、胶囊与图片缩略图同取这一档。
  static const double pressScale = 0.95;

  /// 图形不超过 32 见方的控件（色块、缩略图角上的叉号）按下收缩的倍率：缩到
  /// [pressScale] 只差一两个像素，看不出已经按下。
  static const double pressScaleSmall = 0.9;

  /// 按下反馈的松手回弹时长，与 [pressDown] 用同一条 [flex] 弹簧。
  Duration get pressUp => const Duration(milliseconds: 140);

  /// 玻璃按钮与选中胶囊快速浮起，到位后缩回。
  Duration get glassRise => ZhixinGlassTokens.rise;

  /// 选中胶囊与玻璃按钮松手后回到静息尺寸的时长。
  ///
  /// 比浮起长一档，够透镜落稳又比原先的 240 毫秒更短。
  Duration get glassSettle => ZhixinGlassTokens.settle;

  /// 选中胶囊与玻璃按钮松开后的回落曲线：缓入缓出，起步与落定都柔和，
  /// 全程不过冲。
  Curve get glassSettleCurve => ZhixinGlassTokens.settleCurve;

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
  ///
  /// 过渡途中路由被移除、替换或随整棵导航树重建时，动画停在半路，状态回调不会
  /// 再来；这里同时等路由自己的完成信号 `TransitionRoute.completed`，等待者在
  /// 路由销毁时结束，不再挂在一条永远不会走完的动画上。
  Future<void> afterTransition() async {
    final route = ModalRoute.of(this);
    final routeAnimation = route?.animation;
    final tabs = TabTransition.allOf(this);
    await SchedulerBinding.instance.endOfFrame;
    final pending = <Future<void>>[
      if (_running(routeAnimation) case final animation?) _settled(animation),
      for (final tab in tabs)
        if (_running(tab) case final animation?) _settled(animation),
    ];
    if (pending.isEmpty) return;
    final settled = Future.wait(pending);
    final closed = route?.completed;
    if (closed == null) {
      await settled;
      return;
    }
    await Future.any<void>([settled, closed.then<void>((_) {})]);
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

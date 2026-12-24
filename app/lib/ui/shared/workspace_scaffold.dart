part of 'workspace_widgets.dart';

// 列表页与详情页的滚动骨架、首读占位与页签页框。

/// 监听内容区垂直滚动偏移并驱动 [ZhixinHeader] 折叠与毛玻璃效果的公共骨架。
class _ScrollTrackedScaffold extends StatefulWidget {
  const _ScrollTrackedScaffold({
    this.header,
    required this.child,
    this.resizeToAvoidBottomInset = true,
    this.primaryScrollController,
  });

  final Widget? header;
  final Widget child;
  final bool resizeToAvoidBottomInset;
  final ScrollController? primaryScrollController;

  @override
  State<_ScrollTrackedScaffold> createState() => _ScrollTrackedScaffoldState();
}

class _ScrollTrackedScaffoldState extends State<_ScrollTrackedScaffold>
    with SingleTickerProviderStateMixin {
  static const double _collapseDistance = 40.0;
  final ValueNotifier<double> _scrollProgress = ValueNotifier<double>(0.0);
  AnimationController? _syncController;
  double _syncFrom = 0.0;
  double _syncTo = 0.0;

  @override
  void dispose() {
    _syncController?.dispose();
    _scrollProgress.dispose();
    super.dispose();
  }

  void _syncProgress(double scrollOffset) {
    final target = (scrollOffset / _collapseDistance).clamp(0.0, 1.0);
    if ((target - _scrollProgress.value).abs() <= 0.005) return;
    final duration = context.motionOf(const ZhixinMotion().emphasized);
    if (duration == Duration.zero) {
      _syncController?.stop();
      _scrollProgress.value = target;
      return;
    }
    _syncFrom = _scrollProgress.value;
    _syncTo = target;
    final controller = _syncController ??= AnimationController(vsync: this)
      ..addListener(_onSyncTick);
    controller
      ..duration = duration
      ..forward(from: 0);
  }

  void _onSyncTick() {
    final controller = _syncController;
    if (controller == null) return;
    final t = const ZhixinMotion().springSnappy.transform(controller.value);
    _scrollProgress.value = _syncFrom + (_syncTo - _syncFrom) * t;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (_syncController?.isAnimating ?? false) {
      _syncController!.stop();
    }
    final next = (notification.metrics.pixels / _collapseDistance).clamp(
      0.0,
      1.0,
    );
    // 窗口缩放时滚动范围可能在布局中变化，此时等本帧结束再通知顶栏重建。
    final binding = WidgetsBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      binding.addPostFrameCallback((_) {
        if (mounted) _updateScrollProgress(next);
      });
    } else {
      _updateScrollProgress(next);
    }
    return false;
  }

  void _updateScrollProgress(double next) {
    if ((next - _scrollProgress.value).abs() > 0.005) {
      _scrollProgress.value = next;
    }
  }

  @override
  Widget build(BuildContext context) {
    final header = widget.header;
    // 这里只读 padding 的顶部一项：键盘只改底部 insets，顶部留白在键盘动画期间
    // 不变，这一层因此不会逐帧重建；键盘高度交给 [_PageContentInsets]。
    final topPadding = MediaQuery.paddingOf(context).top;
    final topClearance = header == null
        ? topPadding
        : topPadding + ZhixinHeader.clearanceForContext(context, header);
    final body = PrimaryScrollScope(
      controller: widget.primaryScrollController,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: _PageContentInsets(
          topClearance: topClearance,
          child: widget.child,
        ),
      ),
    );
    final hasBackdropGroup = BackdropGroup.of(context) != null;
    final stack = header == null
        ? body
        : Stack(
            children: [
              Positioned.fill(child: body),
              Positioned(top: 0, left: 0, right: 0, child: header),
            ],
          );
    return ZhixinHeaderScrollScope(
      progress: _scrollProgress,
      onSync: _syncProgress,
      child: forui.FScaffold(
        resizeToAvoidBottomInset: widget.resizeToAvoidBottomInset,
        child: !hasBackdropGroup && header != null
            ? BackdropGroup(child: stack)
            : stack,
      ),
    );
  }
}

/// 详情页内容看到的键盘数据：键盘动画期间每一帧都相等，页面因此不逐帧重建。
///
/// 键盘高度只在这一层读。详情页的让位交给外层 `FScaffold` 的
/// `resizeToAvoidBottomInset`（内容区随键盘缩体），页面里的组件不需要再看
/// `viewInsets`；把 `viewInsets` 归零之后，这一份数据在键盘起落的过程中不变，
/// 订阅到它的列表、输入条与卡片就不会跟着每一帧重建。
class _PageContentInsets extends StatelessWidget {
  const _PageContentInsets({required this.topClearance, required this.child});

  /// 顶栏与状态栏合计占掉的顶部留白。
  final double topClearance;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        padding: media.padding.copyWith(top: topClearance),
        viewInsets: EdgeInsets.zero,
      ),
      child: child,
    );
  }
}

/// 详情页内容与三栏采用相同的最大宽度；页面自建列表控制器时可通过
/// [primaryScrollController] 接入 iOS 状态栏点击回顶。
class DetailScaffold extends StatelessWidget {
  const DetailScaffold({
    super.key,
    this.header,
    this.primaryScrollController,
    this.safeBottom = true,
    this.maxContentWidth,
    required this.child,
  });

  final Widget? header;
  final ScrollController? primaryScrollController;

  /// 是否消费底部系统安全区；自带底部悬浮输入条的页面传假，使列表与胶囊透到
  /// Home Indicator 后方。
  final bool safeBottom;

  /// 放宽正文与标题栏的最大宽度；为空时按单栏阅读宽度。
  final double? maxContentWidth;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scaffold = _ScrollTrackedScaffold(
      header: header,
      primaryScrollController: primaryScrollController,
      child: SafeArea(
        top: false,
        bottom: safeBottom,
        child: PageWidth(child: child),
      ),
    );
    final maxWidth = maxContentWidth;
    if (maxWidth == null) return scaffold;
    return PageWidthScope(maxWidth: maxWidth, child: scaffold);
  }
}

/// 详情页首读的骨架与正文切换：加载期间保留标题栏，内容区按卡片高度摆骨架，
/// 读完之后正文淡入，骨架与正文的替换不在同一帧里整块换掉。
///
/// 设置、开发者、账号与云端备份四页原先各写一份同样的 `Builder`、`FadeIn`
/// 与骨架列表，只有底部留白不同；人格页也把骨架列表与
/// [AfterTransitionBuild] 写了一遍。现在只留这一处，各页的过渡与骨架高度
/// 由同一条规则决定。
class DetailLoadingView extends StatelessWidget {
  const DetailLoadingView({
    super.key,
    required this.loading,
    required this.controller,
    required this.builder,
    this.bottom,
    this.skeleton = const DelayedListSkeleton(rows: 3, rowHeight: 96),
    this.waitForTransition = false,
  });

  /// 是否还在首读；为真时显示骨架，为假时淡入 [builder] 建出的正文。
  final bool loading;

  /// 骨架列表与正文共用的滚动控制器。
  final ScrollController controller;

  /// 读完之后的正文；首读期间不构建，与原先各页的写法一致。
  final WidgetBuilder builder;

  /// 骨架列表的底部留白；为空时按页面级留白。
  final double? bottom;

  /// 加载期间的骨架；默认与这几类详情页的卡片同高。
  final Widget skeleton;

  /// 首读之后等路由推入过渡落定再建正文；没有可等的过渡时只延后一帧。
  ///
  /// 人格页的首帧建树偏重，过渡期间沿用首读等待规则；其余详情页不打开这一项，
  /// 读完立刻显示正文。
  final bool waitForTransition;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    Widget placeholder(BuildContext context) => ListView(
      controller: controller,
      padding: theme.space.scrollInsets(context, bottom: bottom),
      children: [skeleton],
    );
    return Builder(
      builder: (context) {
        if (loading) return placeholder(context);
        // 首读与推入过渡可能重叠：骨架先摆到过渡落定，正文随后整块淡入。
        if (waitForTransition) {
          return AfterTransitionBuild(
            placeholder: placeholder,
            builder: (context) => FadeIn(rise: false, child: builder(context)),
          );
        }
        return FadeIn(
          trigger: loading,
          playOnInit: false,
          rise: false,
          child: builder(context),
        );
      },
    );
  }
}

/// 记录与安排共用的页框：上面一行为分段页签，下面放当前页签的内容。
///
/// 两页的边距与页签位置因此只写一份：换页签时页签本身不移动，内容只在下面换。
/// 搜索与筛选入口都在标题栏右侧，页签上方不再单独留一行。
class TabbedPageFrame extends StatelessWidget {
  const TabbedPageFrame({
    super.key,
    required this.compact,
    required this.tabBar,
    required this.child,
  });

  final bool compact;

  /// 分段页签，由页面给出；为空时页签已经放进标题栏（手机横屏），这里不再
  /// 单独占一行。
  final Widget? tabBar;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final tabs = tabBar;
    // 系统上下分屏只给应用一半高度时，压缩页签上下的固定留白，把高度留给列表。
    return SafeArea(
      bottom: compact,
      child: PageWidth(
        child: Column(
          children: [
            if (tabs != null) ...[
              Padding(
                padding: EdgeInsets.fromLTRB(
                  theme.space.page,
                  compact ? 2 : theme.space.md,
                  theme.space.page,
                  0,
                ),
                child: tabs,
              ),
              SizedBox(height: compact ? 2 : theme.space.sm),
            ],
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

/// 三栏页面（现在、记录、安排）的骨架。
///
/// 三栏外面还有一层带底栏的 [forui.FScaffold]，键盘弹出时它已经按键盘高度把
/// 内容区缩小了一次；页面自己的骨架若再缩一次，内容高度会被扣掉两个键盘高度，
/// 输入区与发送按钮因此被裁掉，键盘上方只剩一条空白。所以这里固定不再按键盘
/// 缩放，需要弹出键盘的详情页仍用 [DetailScaffold] 的默认行为。
class TabScaffold extends StatelessWidget {
  /// 在主栏消费安全区之前判断。键盘起落不改变 viewPadding，避免逐帧切换布局。
  static bool hasShortBody(BuildContext context) {
    final height =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewPaddingOf(context).vertical;
    return height - ZhixinHeader.largeMinHeight < 480;
  }

  const TabScaffold({
    super.key,
    this.header,
    this.primaryScrollController,
    required this.child,
  });

  final Widget? header;

  /// 页面自建列表控制器时传进来，状态栏点击回顶因此对四个主栏同样生效。
  ///
  /// 一页里同时挂着多个可滚动区域时（记录的材料页签、安排的两个页签），只把
  /// 当前页签的控制器交给这一层，另一页签的列表用自己显式的控制器，免得同一个
  /// 控制器挂上两个位置之后回顶失效。
  final ScrollController? primaryScrollController;

  final Widget child;

  @override
  Widget build(BuildContext context) => _ScrollTrackedScaffold(
    header: header,
    primaryScrollController: primaryScrollController,
    resizeToAvoidBottomInset: false,
    child: SafeArea(top: false, bottom: false, child: child),
  );
}

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../application/active_report_service.dart';
import '../application/prefetch_service.dart';
import '../application/update_check_service.dart';
import '../platform/share_intake_channel.dart';
import 'copy.dart';
import 'haptics.dart';
import 'mine_page.dart';
import 'navigation.dart';
import 'now_page.dart';
import 'plan_page.dart';
import 'records_page.dart';
import 'share_intake_sheet.dart';
import 'telemetry_notice.dart';
import 'theme.dart';
import 'update_notice.dart';
import 'zhixin_sheet.dart';

/// 底部四栏（02 第 2.1 节）：现在 / 记录 / 安排 / 我的；账号、设置与其余次级
/// 入口都收在“我的”里。
///
/// 四栏常驻，不按数据版本换 key：返回详情之后由打开它的栏目自己重读数据，
/// 其他栏目的筛选、输入与滚动位置不跟着重建。点底栏切栏，也可以在页面区域
/// 左右划动切到相邻的一栏；划到两头的栏再往外划不换栏。
///
/// 首页先读；首读完成之后（最迟 [preloadDelay]）放行其余三栏在后台订阅，第一次
/// 切过去直接是内容，不再在切栏动画里看一段骨架。放行之前就切过去的栏当场读。
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

/// 首页首读完成之前最多等这么久；读取失败或变慢时由这个时限放行其余三栏。
const Duration preloadDelay = Duration(milliseconds: 600);

/// 切到某一栏之后等这么久再预读它的二级界面：先让切栏动画走完，再读下一层。
const Duration secondaryPrefetchDelay = Duration(milliseconds: 320);

class _HomeShellState extends State<HomeShell> {
  /// 当前栏与跳转请求都走 notifier：切栏只换常驻栈的下标，各栏的构造参数
  /// 不变，切栏那一帧因此不必把各栏一起重建。
  final ValueNotifier<int> _index = ValueNotifier<int>(0);
  final ValueNotifier<RecordsRequest> _recordsRequest =
      ValueNotifier<RecordsRequest>(
        const RecordsRequest(RecordsTab.learning, 0),
      );
  final ValueNotifier<int> _planRequest = ValueNotifier<int>(0);

  /// 其余三栏能否在后台预读；首页首读完成或到 [preloadDelay] 时置真，之后不再变。
  final ValueNotifier<bool> _preload = ValueNotifier<bool>(false);
  final ScrollToTopController _scrollToTop = ScrollToTopController();
  final BackdropKey _backdropKey = BackdropKey();
  Timer? _preloadTimer;

  /// 二级界面的预读；每次切栏排一次，切走时取消还没到点的那一次。
  Timer? _secondaryPrefetchTimer;
  int _secondaryPrefetchSequence = 0;

  /// 各栏页面只建一次；跳转与数据版本都通过 notifier 传，不靠重建。
  List<Widget>? _pages;

  /// 首次说明与更新检查只安排一次，didChangeDependencies 会因主题、语言等变化被多次调用。
  bool _startupChecksScheduled = false;

  /// 联网相关的启动检查是否已经安排：首次启动引导里同意用户须知之前不安排，
  /// 同意之后再从这里开始，匿名统计说明与更新检查都随这一条走。
  bool _networkChecksStarted = false;

  /// 系统分享通道：读取冷启动分享并在运行期接收新分享，弹窗不重叠。
  final ShareIntakeChannel _shareChannel = ShareIntakeChannel();
  bool _handlingShare = false;

  @override
  void initState() {
    super.initState();
    _index.addListener(_onIndexChanged);
    _shareChannel.pending.addListener(_onPendingShareChanged);
    unawaited(_shareChannel.attach());
    // 首页从启动起就是当前栏：首帧之后预读它的二级界面，用户点进记忆时直接有内容。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scheduleSecondaryPrefetch(_areaOf(0));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = AppScope.of(context);
    if (!_startupChecksScheduled) {
      _startupChecksScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _preloadTimer = Timer(preloadDelay, _releasePreload);
      });
    }
    // 引导里同意用户须知之后联网开关才打开；在本机模式下启动时这一段不执行，
    // 在设置里同意之后 HomeShell 重建，从这里补上首次说明与更新检查。
    if (scope.networkAllowed && !_networkChecksStarted) {
      _networkChecksStarted = true;
      final report = scope.accountServices.activeReport;
      final updates = scope.accountServices.updates;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_runStartupChecks(report, updates));
      });
    }
    _pages ??= [
      NowPage(
        key: const ValueKey('now'),
        activeTab: _index,
        tabIndex: 0,
        onOpenLearning: _openLearning,
        onOpenPlan: _openPlan,
        onOpenRecords: () => _openRecords(RecordsTab.learning),
        onOpenMaterials: () => _openRecords(RecordsTab.materials),
        onOpenMemory: _openMemory,
        onFirstRead: _releasePreload,
      ),
      RecordsPage(
        key: const ValueKey('records'),
        activeTab: _index,
        tabIndex: 1,
        request: _recordsRequest,
        onStartQuestion: () => _open(0),
        onOpenLearning: _openLearning,
        onOpenLearningRedo: _openLearningRedo,
        onOpenDiscussion: _openDiscussion,
        preload: _preload,
      ),
      PlanPage(
        key: const ValueKey('plan'),
        activeTab: _index,
        tabIndex: 2,
        request: _planRequest,
        preload: _preload,
      ),
      MinePage(
        key: const ValueKey('mine'),
        activeTab: _index,
        tabIndex: 3,
        preload: _preload,
      ),
    ];
  }

  @override
  void dispose() {
    _index.removeListener(_onIndexChanged);
    _shareChannel.pending.removeListener(_onPendingShareChanged);
    _shareChannel.dispose();
    _preloadTimer?.cancel();
    _secondaryPrefetchTimer?.cancel();
    // 这些 notifier 由各栏共享，页面卸载时还会移除自己的监听，所以不在这里
    // 销毁：跟着 HomeShell 一起被回收即可。
    super.dispose();
  }

  void _onPendingShareChanged() {
    if (!mounted || _handlingShare || _shareChannel.pending.value == null) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_consumePendingShare());
    });
  }

  Future<void> _consumePendingShare() async {
    if (!mounted || _handlingShare) return;
    final payload = _shareChannel.takePending();
    if (payload == null) return;
    _handlingShare = true;
    try {
      await handleIncomingShare(context, payload);
    } finally {
      _handlingShare = false;
      if (mounted && _shareChannel.pending.value != null) {
        _onPendingShareChanged();
      }
    }
  }

  /// 切栏（包括首次切到某一栏）之后预读这一栏的二级界面。
  void _onIndexChanged() => _scheduleSecondaryPrefetch(_areaOf(_index.value));

  /// 首页首读完成（或到 [preloadDelay]）时放行其余三栏预读，只放行一次。
  void _releasePreload() {
    if (!mounted || _preload.value) return;
    _preloadTimer?.cancel();
    _preloadTimer = null;
    _preload.value = true;
  }

  /// 预读排在切栏动画之后；连续切栏时只保留最后一次，不为中间一闪而过的栏读数据。
  void _scheduleSecondaryPrefetch(PrefetchArea area) {
    final sequence = ++_secondaryPrefetchSequence;
    _secondaryPrefetchTimer?.cancel();
    _secondaryPrefetchTimer = Timer(secondaryPrefetchDelay, () {
      if (!mounted || sequence != _secondaryPrefetchSequence) return;
      AppScope.of(context).prefetch.enter(area);
    });
  }

  static PrefetchArea _areaOf(int index) => switch (index) {
    0 => PrefetchArea.now,
    1 => PrefetchArea.records,
    2 => PrefetchArea.plan,
    _ => PrefetchArea.mine,
  };

  /// 首次说明与更新检查都放在启动后的空闲时机。
  ///
  /// 先等首次说明关掉再检查更新，两个弹窗不会叠在一起。本次启动只检查一次；
  /// 网络与校验失败静默，原因由服务写进本机诊断。
  Future<void> _runStartupChecks(
    ActiveReportService report,
    UpdateCheckService updates,
  ) async {
    await showTelemetryNoticeIfNeeded(context, report);
    if (!mounted) return;
    await showStartupUpdateCheck(context, updates);
  }

  void _open(int index) {
    if (!mounted) return;
    if (_index.value == index) {
      if (_scrollToTop.scrollActiveToTop()) {
        ZhixinHaptics.selection();
      }
      return;
    }
    ZhixinHaptics.selection();
    _index.value = index;
  }

  void _openRecords(RecordsTab tab) {
    _recordsRequest.value = RecordsRequest(
      tab,
      _recordsRequest.value.sequence + 1,
    );
    _open(1);
  }

  void _openPlan() {
    _planRequest.value++;
    _open(2);
  }

  Future<void> _openLearning(String questionId) async {
    if (!mounted) return;
    await openLearning(context, questionId);
  }

  Future<void> _openLearningRedo(String questionId) async {
    if (!mounted) return;
    await openLearningRedo(context, questionId);
  }

  Future<void> _openDiscussion(String conversationId) async {
    if (!mounted) return;
    await openDiscussion(context, conversationId);
  }

  Future<void> _openMemory() => openMemory(context);

  /// 悬浮毛玻璃底栏的预留视觉高度（不含系统底部安全区）；内容区将此高度注入
  /// 下层 [MediaQuery.padding.bottom]，确保最末一条能滑出底栏，同时列表滚动时
  /// 会从半透明底栏背后穿过。
  static const double _bottomBarClearance = 68.0;

  @override
  Widget build(BuildContext context) {
    // iOS 端关闭整页左右滑切底栏，把边缘右滑返回与列表行滑动手势留给系统习惯；
    // Android 等其余平台保留左右划动切栏。
    final swipeTabs = defaultTargetPlatform != TargetPlatform.iOS;
    final media = MediaQuery.of(context);
    final bottomInset = media.viewInsets.bottom;
    // 键盘弹出时内容区已经抬到键盘上方，底栏被键盘盖住，不再重复附加底栏预留高度。
    final contentBottomPadding = bottomInset > 0
        ? math.max(
            0.0,
            media.padding.bottom + _bottomBarClearance - bottomInset,
          )
        : media.padding.bottom + _bottomBarClearance;
    final contentPadding = media.padding.copyWith(bottom: contentBottomPadding);
    return ZhixinSheetBackdrop(
      child: ValueListenableBuilder<int>(
        valueListenable: _index,
        builder: (context, index, _) => forui.FScaffold(
          resizeToAvoidBottomInset: false,
          child: BackdropGroup(
            backdropKey: _backdropKey,
            child: Stack(
              children: [
                // 换栏时新栏从切换方向滑入、旧栏向相反方向滑出；各栏仍然常驻，
                // 状态不随切换重建。键盘弹出时内容区避开键盘高度，底栏留在最下层。
                Positioned.fill(
                  bottom: bottomInset,
                  child: MediaQuery(
                    data: media.copyWith(padding: contentPadding),
                    child: ScrollToTopScope(
                      controller: _scrollToTop,
                      child: TabSlideStack(
                        index: index,
                        onSwipe: swipeTabs ? _open : null,
                        children: _pages ?? const [],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _BottomBar(index: index, onChange: _open),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// iOS 风格半透明毛玻璃底栏：
/// 顶部 0.5pt 发丝分隔线 + 背景高斯模糊 + 选中态颜色过渡与轻量弹簧微弹反馈。
class _BottomBar extends StatelessWidget {
  const _BottomBar({required this.index, required this.onChange});

  static const _items = [
    (FLucideIcons.house, tabNow),
    (FLucideIcons.history, tabRecords),
    (FLucideIcons.calendarClock, tabPlan),
    (FLucideIcons.circleUserRound, tabMine),
  ];
  static const _itemPadding = 4.0;
  static const _iconSize = 22.0;
  static const _blurSigma = 20.0;
  static final _blurFilter = ImageFilter.blur(
    sigmaX: _blurSigma,
    sigmaY: _blurSigma,
  );

  final int index;
  final ValueChanged<int> onChange;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light =
        forui.FTheme.of(context).colors.brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;
    final barColor = reduceTransparency
        ? theme.colors.card
        : theme.colors.card.withValues(alpha: light ? 0.82 : 0.78);
    // 左右与页面同一档边距，四个标签与上面的内容区两端对齐；无胶囊指示块，
    // 贴合 iOS Tab Bar 的简洁比例。
    final barPadding = EdgeInsets.symmetric(
      horizontal: ZhixinSpace.pageInset,
      vertical: theme.space.tight,
    );
    final barContent = DecoratedBox(
      decoration: BoxDecoration(
        color: barColor,
        border: Border(
          top: BorderSide(
            color: theme.colors.outlineVariant.withValues(
              alpha: light ? 0.85 : 0.7,
            ),
            width: 0.5,
          ),
        ),
      ),
      child: forui.FBottomNavigationBar(
        index: index,
        onChange: onChange,
        safeAreaBottom: true,
        style: .delta(
          decoration: const .value(BoxDecoration()),
          padding: .value(barPadding),
          itemStyle: .delta(
            padding: const .value(EdgeInsets.all(_itemPadding)),
            // 文字色与字重都在主题里配好，这里只定间距与按下动效。
            spacing: theme.space.xs,
            tappableStyle: const .delta(
              motion: .delta(bounceTween: forui.FTappableMotion.noBounceTween),
            ),
          ),
        ),
        children: [
          for (final (i, (icon, label)) in _items.indexed)
            forui.FBottomNavigationBarItem(
              icon: SizedBox(
                height: _iconSize,
                child: _TabBarIcon(
                  icon: icon,
                  selected: i == index,
                  activeColor: theme.colors.primary,
                  inactiveColor: theme.colors.onSurfaceVariant,
                ),
              ),
              label: TweenAnimationBuilder<Color?>(
                tween: ColorTween(
                  end: i == index
                      ? theme.colors.primary
                      : theme.colors.onSurfaceVariant,
                ),
                duration: context.motionOf(theme.motion.fast),
                curve: theme.motion.move,
                builder: (context, color, _) =>
                    Text(label, style: TextStyle(color: color)),
              ),
            ),
        ],
      ),
    );
    return RepaintBoundary(
      child: reduceTransparency
          ? barContent
          : ClipRect(
              child: BackdropFilter.grouped(
                filter: _blurFilter,
                child: barContent,
              ),
            ),
    );
  }
}

/// 底栏图标：颜色随选中态平滑过渡，选中瞬间附带 0.92 → 1.0 弹簧微弹，静息态保持 1.0。
class _TabBarIcon extends StatefulWidget {
  const _TabBarIcon({
    required this.icon,
    required this.selected,
    required this.activeColor,
    required this.inactiveColor,
  });

  final IconData icon;
  final bool selected;
  final Color activeColor;
  final Color inactiveColor;

  @override
  State<_TabBarIcon> createState() => _TabBarIconState();
}

class _TabBarIconState extends State<_TabBarIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    value: 1.0,
  );
  late final Animation<double> _scale = Tween<double>(begin: 0.92, end: 1.0)
      .animate(
        CurvedAnimation(
          parent: _pulse,
          curve: const ZhixinMotion().springSnappy,
        ),
      );

  @override
  void didUpdateWidget(covariant _TabBarIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.selected && widget.selected) {
      final duration = context.motionOf(const ZhixinMotion().spring);
      if (duration == Duration.zero) {
        _pulse.value = 1.0;
      } else {
        _pulse.duration = duration;
        _pulse.forward(from: 0.0);
      }
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final targetColor = widget.selected
        ? widget.activeColor
        : widget.inactiveColor;
    return ScaleTransition(
      scale: _scale,
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: targetColor),
        duration: context.motionOf(theme.motion.fast),
        curve: theme.motion.move,
        builder: (context, color, _) =>
            Icon(widget.icon, size: _BottomBar._iconSize, color: color),
      ),
    );
  }
}

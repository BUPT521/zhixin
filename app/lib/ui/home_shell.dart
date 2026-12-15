import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../application/active_report_service.dart';
import '../application/prefetch_service.dart';
import '../application/update_check_service.dart';
import '../platform/share_intake_channel.dart';
import '../plugins/share/share_intake_plugin.dart';
import 'copy.dart';
import 'haptics.dart';
import 'mine_page.dart';
import 'navigation.dart';
import 'now_page.dart';
import 'plan_page.dart';
import 'records_page.dart';
import 'share_intake_sheet.dart';
import 'study_surface.dart';
import 'telemetry_notice.dart';
import 'theme.dart';
import 'update_notice.dart';
import 'zhixin_bottom_bar.dart';
import 'zhixin_glass.dart';
import 'zhixin_toast.dart';

/// 底部四栏（02 第 2.1 节）：现在 / 记录 / 安排 / 我的；账号、设置与其余次级
/// 入口都收在“我的”里。
///
/// 四栏常驻，不按数据版本换 key：返回详情之后由打开它的栏目自己重读数据，
/// 其他栏目的筛选、输入与滚动位置不跟着重建。切栏只走底栏的点按与拖动，
/// 页面区域不接左右划动：列表行有自己的左右滑快捷动作，页面先接走横拖会让
/// 行跟着偏移，切栏也常常切不成。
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

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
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

  /// 系统分享与分屏拖拽通道：读取冷启动分享并在运行期接收新分享与拖拽，弹窗不重叠。
  final ShareIntakeChannel _shareChannel = ShareIntakeChannel();
  StudySurface? _surface;
  bool _handlingShare = false;
  String? _activeShareFingerprint;
  Set<String> _activeSharePaths = const <String>{};
  String? _lastAcceptedFingerprint;
  DateTime? _lastAcceptedAt;
  OverlayEntry? _dragOverlay;

  /// 各栏页面只建一次；跳转与数据版本都通过 notifier 传，不靠重建。
  List<Widget>? _pages;

  /// 首次说明与更新检查只安排一次，didChangeDependencies 会因主题、语言等变化被多次调用。
  bool _startupChecksScheduled = false;

  /// 联网相关的启动检查是否已经安排：首次启动引导里同意用户须知之前不安排，
  /// 同意之后再从这里开始，匿名统计说明与更新检查都随这一条走。
  bool _networkChecksStarted = false;

  /// 换空间之后要在新页面上说的一句：登录成功，或会话过期。
  ///
  /// 登录、退出登录与会话过期都会重建整棵界面，原来的页面在请求返回之前就已
  /// 卸载，提示因此先交给应用根部保存，新的首页挂上之后读走一次。
  void _showPendingAccountNotice() {
    final notice = AppScope.of(context).takeAccountNotice();
    if (notice.isEmpty) return;
    if (notice == 'session_expired') {
      showActionToast(
        context,
        '登录已失效，请重新登录',
        label: '去登录',
        onPressed: () => unawaited(openAccount(context)),
      );
      return;
    }
    const prefix = 'signed_in:';
    final label = notice.startsWith(prefix)
        ? notice.substring(prefix.length)
        : '';
    showToast(context, label.isEmpty ? '已登录' : '已登录：$label');
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _index.addListener(_onIndexChanged);
    _shareChannel.pending.addListener(_onPendingShareChanged);
    _shareChannel.dragActive.addListener(_onDragActiveChanged);
    unawaited(_shareChannel.attach());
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
        _showPendingAccountNotice();
        _surface = StudySurface(context, scope, () => _open(0))..attach();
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
        onOpenLearningRedo: _openLearningRedo,
        onOpenDiscussion: _openDiscussion,
        onOpenPlan: _openPlan,
        onOpenRecords: () => _openRecords(RecordsTab.learning),
        onOpenMaterials: () => _openRecords(RecordsTab.materials),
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
    WidgetsBinding.instance.removeObserver(this);
    _index.removeListener(_onIndexChanged);
    _shareChannel.pending.removeListener(_onPendingShareChanged);
    _shareChannel.dragActive.removeListener(_onDragActiveChanged);
    _removeDragOverlay();
    _surface?.dispose();
    _shareChannel.dispose();
    _preloadTimer?.cancel();
    _secondaryPrefetchTimer?.cancel();
    // 这些 notifier 由各栏共享，页面卸载时还会移除自己的监听，所以不在这里
    // 销毁：跟着 HomeShell 一起被回收即可。
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // 分享面板只在回到前台之后创建：在后台创建的面板不会可靠地显示在当前页
    // 上方，看起来就像没有收到分享；返回首页时又会被发现。
    if (_shareChannel.pending.value == null) return;
    _onPendingShareChanged();
  }

  void _onDragActiveChanged() {
    if (!mounted) return;
    if (_shareChannel.dragActive.value) {
      if (_dragOverlay != null) return;
      final overlay = Overlay.maybeOf(context);
      if (overlay == null) return;
      final pluginEnabled = AppScope.of(context).services.plugins.runtime
          .isEnabled(shareIntakeManifest.id);
      final entry = OverlayEntry(
        builder: (overlayContext) {
          final theme = overlayContext.zhixin;
          return IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(
                  color: pluginEnabled
                      ? theme.colors.primary.withValues(alpha: 0.45)
                      : theme.colors.outline,
                  width: 3,
                ),
              ),
              child: SafeArea(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: EdgeInsets.only(bottom: theme.space.xl),
                    child: ZhixinLiquidGlass(
                      subtleShadow: true,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: theme.space.lg,
                          vertical: theme.space.sm,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              pluginEnabled
                                  ? FLucideIcons.fileUp
                                  : FLucideIcons.ban,
                              size: 18,
                              color: pluginEnabled
                                  ? theme.colors.primary
                                  : theme.colors.onSurfaceVariant,
                            ),
                            SizedBox(width: theme.space.xs),
                            Text(
                              pluginEnabled ? '松开以带入或导入知新' : '「分享到知新」插件已停用',
                              style: theme.text.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
      _dragOverlay = entry;
      overlay.insert(entry);
    } else {
      _removeDragOverlay();
    }
  }

  void _removeDragOverlay() {
    _dragOverlay?.remove();
    _dragOverlay = null;
  }

  Set<String> _payloadPaths(SharePayload payload) => {
    if (payload.file case final doc?) doc.path,
    ...payload.imagePaths,
  };

  void _onPendingShareChanged() {
    final pending = _shareChannel.pending.value;
    if (!mounted || pending == null) return;
    if (_handlingShare) {
      if (pending.contentFingerprint == _activeShareFingerprint) {
        final dropped = _shareChannel.takePending();
        if (dropped != null &&
            _payloadPaths(dropped)
                .every((path) => !_activeSharePaths.contains(path))) {
          unawaited(cleanupSharePayloadFiles(dropped));
        }
      }
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_consumePendingShare());
    });
  }

  Future<void> _consumePendingShare() async {
    if (!mounted || _handlingShare) return;
    // 从其他应用分享过来时，通道消息通常先于 onResume 到达。此时先把内容留在
    // pending 里，回到前台再弹面板，面板才会盖在当前页上。
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    final payload = _shareChannel.takePending();
    if (payload == null) return;
    final fingerprint = payload.contentFingerprint;
    final lastAt = _lastAcceptedAt;
    if (!payload.hasError &&
        lastAt != null &&
        _lastAcceptedFingerprint == fingerprint &&
        DateTime.now().difference(lastAt) < const Duration(seconds: 3)) {
      await cleanupSharePayloadFiles(payload);
      return;
    }
    _handlingShare = true;
    _activeShareFingerprint = fingerprint;
    _activeSharePaths = _payloadPaths(payload);
    try {
      final accepted = await handleIncomingShare(context, payload);
      if (accepted) {
        _lastAcceptedFingerprint = fingerprint;
        _lastAcceptedAt = DateTime.now();
      }
    } finally {
      _handlingShare = false;
      _activeShareFingerprint = null;
      _activeSharePaths = const <String>{};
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

  static const List<ZhixinBottomBarItem> _items = [
    ZhixinBottomBarItem(icon: FLucideIcons.house, label: tabNow),
    ZhixinBottomBarItem(icon: FLucideIcons.history, label: tabRecords),
    ZhixinBottomBarItem(icon: FLucideIcons.calendarClock, label: tabPlan),
    ZhixinBottomBarItem(icon: FLucideIcons.circleUserRound, label: tabMine),
  ];

  @override
  Widget build(BuildContext context) {
    // 这里只取键盘起落过程中不变的两项：系统安全区与底栏预留高度。键盘高度由
    // [_KeyboardArea] 单独读取，本页、四栏与底栏在键盘动画期间保持同一份 widget
    // 实例，不跟着每一帧的 insets 重建。
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final restingPadding = EdgeInsets.fromLTRB(
      viewPadding.left,
      viewPadding.top,
      viewPadding.right,
      viewPadding.bottom + ZhixinBottomBar.clearanceFor(context),
    );
    return forui.FScaffold(
      resizeToAvoidBottomInset: false,
      child: BackdropGroup(
        backdropKey: _backdropKey,
        child: Stack(
          children: [
            // 换栏时新栏从切换方向滑入、旧栏向相反方向滑出；各栏仍然常驻，
            // 状态不随切换重建。键盘弹出时内容区避开键盘高度，底栏留在最下层。
            Positioned.fill(
              child: _KeyboardArea(
                restingPadding: restingPadding,
                child: ScrollToTopScope(
                  controller: _scrollToTop,
                  child: ValueListenableBuilder<int>(
                    valueListenable: _index,
                    builder: (context, index, _) => TabSlideStack(
                      index: index,
                      // 页面区域不接左右划动切栏：列表行有自己的左右滑动作，
                      // 横拖常常先被页面接走，切栏没切成，行还跟着偏移。切栏
                      // 只走底栏，划动这一层留给首次启动引导。
                      children: _pages ?? const [],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: ValueListenableBuilder<int>(
                valueListenable: _index,
                builder: (context, index, _) => ZhixinBottomBar(
                  index: index,
                  items: _items,
                  onChange: _open,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 键盘让位：只有这一层跟着 `viewInsets` 重建，页面与底栏保持同一份 widget 实例。
///
/// 键盘弹出与收起的过程里 insets 每一帧都在变，内容区按当帧高度让位，与系统键盘
/// 同一帧、同一进度；页面拿到的 [MediaQuery] 在动画期间每帧相等——`viewInsets`
/// 归零，底边内边距只在“键盘收起”与“键盘弹起”两档固定值之间换一次——因此页面
/// 只在键盘起落的那一帧重建一次，中间每帧只剩一次布局与绘制。
///
/// 底边内边距只在两档之间换：键盘收起取 [restingPadding]（系统安全区加底栏预留
/// 高度），键盘弹起取 0（内容区已经结束在键盘上沿，底栏被键盘盖住，不再留白）。
/// 不用 `MediaQuery.padding.bottom` 是因为它等于 `viewPadding` 减 `viewInsets`，
/// 随键盘每帧变化，页面会跟着每帧重建。
class _KeyboardArea extends StatelessWidget {
  const _KeyboardArea({required this.restingPadding, required this.child});

  /// 键盘收起时内容区的内边距：系统安全区加底栏预留高度。
  final EdgeInsets restingPadding;

  /// 内容区：键盘起落的过程中始终是同一个实例，因此不随之重建。
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final keyboardHeight = media.viewInsets.bottom;
    return Padding(
      // 让位与键盘同一帧：用当帧高度，不取上一次的落点。
      padding: EdgeInsets.only(bottom: keyboardHeight),
      child: MediaQuery(
        // 键盘弹起时内容区结束在键盘上沿，底栏被键盘盖住，底部不再为安全区与
        // 底栏留空；动画过程中只有让位在变，这里的数据保持不变。
        data: media.copyWith(
          padding: keyboardHeight > 0
              ? restingPadding.copyWith(bottom: 0)
              : restingPadding,
          viewInsets: EdgeInsets.zero,
        ),
        child: child,
      ),
    );
  }
}

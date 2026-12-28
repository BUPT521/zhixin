import 'dart:async';

import 'package:flutter/services.dart' show MethodChannel;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/active_report_service.dart';
import '../../application/sync_event_watcher.dart';
import '../../application/update_check_service.dart';
import '../../platform/share_intake_channel.dart';
import '../shared/copy.dart';
import '../design/haptics.dart';
import '../design/keyboard_inset.dart';
import '../design/zhixin_composer.dart' show requestComposerKeyboard;
import 'library_detail_pane.dart';
import 'mine_page.dart';
import 'navigation.dart';
import 'now_page.dart';
import 'plan_actions.dart';
import 'question_capture_button.dart';
import 'quick_create.dart';
import 'records_page.dart';
import 'share_intake_sheet.dart';
import 'study_surface.dart';
import 'telemetry_notice.dart';
import '../design/theme.dart';
import 'update_notice.dart';
import '../design/zhixin_bottom_bar.dart';
import '../design/zhixin_glass.dart';
import '../design/zhixin_side_rail.dart';
import '../design/zhixin_toast.dart';

/// 底部三栏（界面重设计方案第 3 节）：对话 / 学习库 / 我的；账号、设置与其余
/// 次级入口都收在“我的”里。标签并入学习库顶部的筛选条，待办在对话首屏出现，
/// 两者都不再单独占一栏。打开应用落在“对话”首屏（ADR-0154 决定 1）。
///
/// 三栏常驻，不按数据版本换 key：返回详情之后由打开它的栏目自己重读数据，
/// 其他栏目的筛选、输入与滚动位置不跟着重建。切栏只走底栏的点按与拖动，
/// 页面区域不接左右划动：列表行有自己的左右滑快捷动作，页面先接走横拖会让
/// 行跟着偏移，切栏也常常切不成。
///
/// 首页先读；首读完成之后（最迟 [preloadDelay]）放行其余两栏在后台订阅，第一次
/// 切过去直接是内容，不再在切栏动画里看一段骨架。放行之前就切过去的栏当场读。
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

/// 首页首读完成之前最多等这么久；读取失败或变慢时由这个时限放行其余三栏。
const Duration preloadDelay = Duration(milliseconds: 600);

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  /// 当前栏与跳转请求都走 notifier：切栏只换常驻栈的下标，各栏的构造参数
  /// 不变，切栏那一帧因此不必把各栏一起重建。
  final ValueNotifier<int> _index = ValueNotifier<int>(0);
  final _questionFocus = FocusNode();
  final _libraryPane = LibraryPaneController();
  bool _libraryFullPage = false;

  void _syncLibraryNavigation() {
    final fullPage = _index.value == 1 && _libraryPane.fullPage;
    if (_libraryFullPage != fullPage) {
      setState(() => _libraryFullPage = fullPage);
    }
  }

  final ValueNotifier<RecordsRequest> _recordsRequest =
      ValueNotifier<RecordsRequest>(
        const RecordsRequest(RecordsTab.discussions, 0),
      );

  /// 其余两栏能否在后台预读；首页首读完成或到 [preloadDelay] 时置真，之后不再变。
  final ValueNotifier<bool> _preload = ValueNotifier<bool>(false);
  final ScrollToTopController _scrollToTop = ScrollToTopController();
  final BackdropKey _backdropKey = BackdropKey();
  Timer? _preloadTimer;
  SyncEventWatcher? _syncEvents;
  Timer? _cloudTimer;
  static const _network = MethodChannel('com.zhixin.app/network');
  int _idleTicks = 0;
  void _activity(PointerEvent event) {
    if (event is PointerDownEvent) _idleTicks = 0;
  }

  void _watchCloud() {
    _cloudTimer?.cancel();
    _idleTicks = 0;
    _cloudTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted) return;
      _idleTicks++;
      if (_syncEvents?.connected != true &&
          (_idleTicks <= 6 || _idleTicks % 3 == 0)) {
        _refreshCloud();
      }
    });
  }

  /// 系统分享与分屏拖拽通道：读取冷启动分享并在运行期接收新分享与拖拽，弹窗不重叠。
  late final _shareChannel = ShareIntakeChannel(onShare: _enqueueShare);
  // 确认中的内容仍留在队列内去重；失焦时，拖拽可先于排队的普通分享确认。
  final _shares = <String, SharePayload>{};
  StudySurface? _surface;
  String? _activeShare;
  bool _checkingDrag = false;
  Completer<void>? _fileReviewResume;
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

  /// 换空间之后要在新页面上说的一句：会话过期。
  ///
  /// 会话过期会重建整棵界面，原来的页面在请求返回之前就已
  /// 卸载，提示因此先交给应用根部保存，新的首页挂上之后读走一次。
  void _showPendingAccountNotice() {
    final notice = AppScope.of(context).takeAccountNotice();
    if (notice != 'session_expired') return;
    showActionToast(
      context,
      '登录已失效，请重新登录',
      label: '去登录',
      onPressed: () => unawaited(openAccount(context)),
    );
  }

  @override
  void initState() {
    super.initState();
    _index.addListener(_syncLibraryNavigation);
    _libraryPane.addListener(_syncLibraryNavigation);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.pointerRouter.addGlobalRoute(_activity);
    _network.setMethodCallHandler((call) async {
      if (mounted && call.method == 'meteringChanged') {
        await AppScope.of(context).accountServices.sync.networkChanged();
      }
      if (mounted &&
          call.method == 'online' &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _refreshCloud(online: true);
      }
    });
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      _watchCloud();
    }
    _shareChannel.dragActive.addListener(_onDragActiveChanged);
    unawaited(_shareChannel.attach());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _libraryPane.updateLayout(canSplit: RecordsPage.canSplit(context));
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
    // 在设置里同意之后 NetworkAllowedScope 重建，从这里补上首次说明与更新检查。
    final networkAllowed = NetworkAllowedScope.of(context);
    if (!networkAllowed) {
      _syncEvents?.dispose();
      _syncEvents = null;
    } else {
      final sync = scope.accountServices.sync;
      if (!identical(_syncEvents?.sync, sync)) {
        _syncEvents?.dispose();
        _syncEvents = SyncEventWatcher(sync);
      }
      _syncEvents!.setActive(
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
      );
    }
    if (networkAllowed && !_networkChecksStarted) {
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
        inputFocus: _questionFocus,
        activeTab: _index,
        tabIndex: 0,
        onOpenLearning: _openLearning,
        onOpenFreshAttempt: _openFreshAttempt,
        onOpenDiscussion: _openDiscussion,
        onOpenRecords: () => _openRecords(RecordsTab.questions),
        onOpenMaterials: _openMaterialImport,
        onOpenDiscussions: () => _openRecords(RecordsTab.discussions),
        onFirstRead: _releasePreload,
      ),
      RecordsPage(
        key: const ValueKey('records'),
        paneController: _libraryPane,
        activeTab: _index,
        tabIndex: 1,
        request: _recordsRequest,
        onStartQuestion: _startQuestion,
        onOpenLearning: _openLearning,
        onOpenFreshAttempt: _openFreshAttempt,
        onOpenDiscussion: _openDiscussion,
        preload: _preload,
      ),
      MinePage(
        key: const ValueKey('mine'),
        activeTab: _index,
        tabIndex: 2,
        preload: _preload,
      ),
    ];
  }

  @override
  void dispose() {
    _index.removeListener(_syncLibraryNavigation);
    _questionFocus.dispose();
    _libraryPane.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _syncEvents?.dispose();
    WidgetsBinding.instance.pointerRouter.removeGlobalRoute(_activity);
    _network.setMethodCallHandler(null);
    _cloudTimer?.cancel();
    // 当前面板负责清理自己的临时文件，其余内容不能随空间切换带给下一个账号。
    for (final entry in _shares.entries) {
      if (entry.key != _activeShare) {
        unawaited(cleanupSharePayloadFiles(entry.value));
      }
    }
    _shares.clear();
    _fileReviewResume?.complete();
    _shareChannel.dragActive.removeListener(_onDragActiveChanged);
    _removeDragOverlay();
    _surface?.dispose();
    _shareChannel.dispose();
    _preloadTimer?.cancel();
    // 这些 notifier 由各栏共享，页面卸载时还会移除自己的监听，所以不在这里
    // 销毁：跟着 HomeShell 一起被回收即可。
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncEvents?.setActive(state == AppLifecycleState.resumed);
    if (state != AppLifecycleState.resumed) {
      _cloudTimer?.cancel();
      if (state == AppLifecycleState.paused && mounted) {
        final scope = AppScope.of(context);
        if (scope.networkAllowed) {
          unawaited(scope.accountServices.sync.flushEdits());
        }
      }
      return;
    }
    _watchCloud();
    _refreshCloud();
    _fileReviewResume?.complete();
    _fileReviewResume = null;
    // 普通分享和失焦期间未能确认窗口可见的拖拽，回到前台再处理。
    _scheduleShare();
  }

  void _onDragActiveChanged() {
    if (!mounted) return;
    if (_shareChannel.dragActive.value) {
      if (_dragOverlay != null) return;
      final overlay = Overlay.maybeOf(context);
      if (overlay == null) return;
      final entry = OverlayEntry(
        builder: (overlayContext) {
          final theme = overlayContext.zhixin;
          return IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(
                  color: theme.colors.primary.withValues(alpha: 0.45),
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
                              FLucideIcons.fileUp,
                              size: 18,
                              color: theme.colors.primary,
                            ),
                            SizedBox(width: theme.space.xs),
                            Text('松开以带入或导入知新', style: theme.text.bodyMedium),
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

  void _enqueueShare(SharePayload payload) {
    if (!mounted) {
      unawaited(cleanupSharePayloadFiles(payload));
      return;
    }
    _shares.putIfAbsent(payload.contentFingerprint, () => payload);
    _scheduleShare();
  }

  void _scheduleShare() {
    if (_activeShare != null || _shares.isEmpty) return;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (mounted) unawaited(_consumePendingShare());
    });
    // 已经在前台且没有动画时，通道回调本身不会触发下一帧。
    binding.ensureVisualUpdate();
  }

  Future<void> _consumePendingShare() async {
    if (_activeShare != null || _shares.isEmpty) return;
    final binding = WidgetsBinding.instance;
    final lifecycle = binding.lifecycleState;
    final MapEntry<String, SharePayload> entry;
    if (lifecycle == AppLifecycleState.inactive) {
      // 分屏拖拽不会转移窗口焦点。等宿主核实可见性期间，前台回调可能已消费队列。
      final drag = _shares.entries.where((e) => e.value.isDrag).firstOrNull;
      if (drag == null || _checkingDrag) return;
      _checkingDrag = true;
      final visible = await _shareChannel.canPresentDrag();
      _checkingDrag = false;
      if (!mounted ||
          !visible ||
          binding.lifecycleState != AppLifecycleState.inactive ||
          _activeShare != null ||
          _shares[drag.key] != drag.value) {
        return;
      }
      entry = drag;
    } else {
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
      entry = _shares.entries.first;
    }
    final fingerprint = entry.key;
    final payload = entry.value;
    _activeShare = fingerprint;
    try {
      final lastAt = _lastAcceptedAt;
      if (!payload.hasError &&
          lastAt != null &&
          _lastAcceptedFingerprint == fingerprint &&
          DateTime.now().difference(lastAt) < const Duration(seconds: 3)) {
        await cleanupSharePayloadFiles(payload);
        return;
      }
      if (await handleIncomingShare(
        context,
        payload,
        beforeFileReview: () => _waitForFileReview(payload),
      )) {
        _lastAcceptedFingerprint = fingerprint;
        _lastAcceptedAt = DateTime.now();
      }
    } finally {
      _shares.remove(fingerprint);
      _activeShare = null;
      if (mounted) _scheduleShare();
    }
  }

  // 读取文档期间可能锁屏或退到后台。保留已读取的内容，恢复前台后再确认。
  Future<void> _waitForFileReview(SharePayload payload) async {
    final binding = WidgetsBinding.instance;
    while (mounted) {
      final state = binding.lifecycleState;
      if (state == null || state == AppLifecycleState.resumed) return;
      if (state == AppLifecycleState.inactive && payload.isDrag) {
        final visible = await _shareChannel.canPresentDrag();
        if (binding.lifecycleState != state) continue;
        if (!mounted || visible) return;
      }
      await (_fileReviewResume ??= Completer<void>()).future;
    }
  }

  /// 首页首读完成（或到 [preloadDelay]）时放行其余三栏预读，只放行一次。
  void _releasePreload() {
    if (!mounted || _preload.value) return;
    _preloadTimer?.cancel();
    _preloadTimer = null;
    _preload.value = true;
  }

  /// 首次说明与更新检查都放在启动后的空闲时机。
  ///
  /// 先等首次说明关掉再检查更新，两个弹窗不会叠在一起。本次启动只检查一次；
  /// 网络与校验失败静默，原因由服务写进本机诊断。
  Future<void> _runStartupChecks(
    ActiveReportService report,
    UpdateCheckService updates,
  ) async {
    await showReportingNoticeIfNeeded(context, report);
    if (!mounted) return;
    await showStartupUpdateCheck(context, updates);
  }

  void _refreshCloud({bool online = false}) {
    final scope = AppScope.of(context);
    if (scope.networkAllowed) {
      unawaited(
        scope.accountServices.sync.refreshIfStale(
          minAge: const Duration(seconds: 3),
          online: online,
        ),
      );
    }
  }

  void _open(int index) {
    if (!mounted) return;
    if (index == 1) _refreshCloud();
    if (_index.value == index) {
      if (_scrollToTop.scrollActiveToTop()) {
        ZhixinHaptics.selection();
      }
      return;
    }
    if (_index.value == 0) _questionFocus.unfocus();
    ZhixinHaptics.selection();
    _index.value = index;
  }

  /// 复用对话页已写的内容。切栏完成布局后才交出焦点，避免焦点留在查找页。
  void _startQuestion() {
    if (!mounted) return;
    if (_index.value != 0) _open(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _index.value == 0 &&
          ModalRoute.isCurrentOf(context) != false) {
        requestComposerKeyboard(_questionFocus);
      }
    });
  }

  void _openMaterialImport() =>
      _openRecords(RecordsTab.materials, openCreate: true);

  void _openRecords(RecordsTab tab, {bool openCreate = false}) {
    _recordsRequest.value = RecordsRequest(
      tab,
      _recordsRequest.value.sequence + 1,
      openCreate: openCreate,
    );
    _open(1);
  }

  /// 从加号打开已有流程。待办留在当前栏目填写，不打断阅读或提问。
  Future<void> _showCreateMenu() async {
    // 系统返回只收起键盘，焦点可能仍在提问框。先解除焦点，避免菜单或表单
    // 关闭时重启输入法；选择“新建讨论”时由 _startQuestion 主动恢复。
    if (_index.value == 0) _questionFocus.unfocus();
    final kind = await showQuickCreateSheet(context);
    if (!mounted || kind == null) return;
    switch (kind) {
      case QuickCreateKind.material:
        _openMaterialImport();
      case QuickCreateKind.discussion:
        _startQuestion();
      case QuickCreateKind.question:
        await captureQuestion(context, onOpenLearning: _openLearning);
      case QuickCreateKind.todo:
        await TodoActions.add(context);
    }
  }

  Future<void> _openLearning(String questionId) async {
    if (!mounted) return;
    await openLearning(context, questionId);
  }

  Future<void> _openFreshAttempt(String questionId) async {
    if (!mounted) return;
    await openFreshAttempt(context, questionId);
  }

  Future<void> _openDiscussion(String conversationId) async {
    if (!mounted) return;
    await openDiscussion(context, conversationId);
  }

  static const List<ZhixinBottomBarItem> _items = [
    ZhixinBottomBarItem(icon: FLucideIcons.messageCircle, label: tabDialogue),
    ZhixinBottomBarItem(icon: FLucideIcons.library, label: tabLearning),
    ZhixinBottomBarItem(icon: FLucideIcons.circleUserRound, label: tabMine),
  ];

  @override
  Widget build(BuildContext context) {
    // 这里只取键盘起落过程中不变的两项：系统安全区与底栏预留高度。键盘高度由
    // [_KeyboardArea] 单独读取，本页、四栏与底栏在键盘动画期间保持同一份 widget
    // 实例，不跟着每一帧的 insets 重建。
    final viewPadding = MediaQuery.viewPaddingOf(context);
    // 宽屏（界面重设计方案第 6 节）：底栏移到左侧竖排，内容区让出左侧，底部
    // 只留系统安全区；分屏变窄时回到底栏。各栏页面仍是同一份实例，切换宽窄
    // 只换内边距，筛选、输入与滚动位置都留着。
    final wide = ZhixinSideRail.isWide(context);
    final restingPadding = viewPadding.copyWith(
      left: !_libraryFullPage && wide
          ? viewPadding.left + ZhixinSideRail.clearance
          : null,
      bottom: !_libraryFullPage && !wide
          ? viewPadding.bottom + ZhixinBottomBar.clearanceFor(context)
          : null,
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
            if (!_libraryFullPage && wide)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                child: ValueListenableBuilder<int>(
                  valueListenable: _index,
                  builder: (context, index, _) => ZhixinSideRail(
                    index: index,
                    items: _items,
                    onChange: _open,
                    onCreate: _showCreateMenu,
                  ),
                ),
              )
            else if (!_libraryFullPage)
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
                    onCreate: _showCreateMenu,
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
class _KeyboardArea extends StatefulWidget {
  const _KeyboardArea({required this.restingPadding, required this.child});

  /// 键盘收起时内容区的内边距：系统安全区加底栏预留高度。
  final EdgeInsets restingPadding;

  /// 内容区：键盘起落的过程中始终是同一个实例，因此不随之重建。
  final Widget child;

  @override
  State<_KeyboardArea> createState() => _KeyboardAreaState();
}

class _KeyboardAreaState extends State<_KeyboardArea> {
  bool _otherRouteKeyboard = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 查找或弹窗的输入法不应抬升背后的首页。返回时路由先切换，
    // 键盘后收起，期间仍沿用原来的停靠位。主页面接手编辑时立即恢复。
    final current = ModalRoute.isCurrentOf(context) != false;
    if (MediaQuery.viewInsetsOf(context).bottom == 0) {
      _otherRouteKeyboard = false;
    } else if (!current) {
      _otherRouteKeyboard = true;
    } else if (_otherRouteKeyboard) {
      final focus = FocusManager.instance.primaryFocus?.context;
      if (focus != null &&
          focus.mounted &&
          focus.findAncestorStateOfType<_KeyboardAreaState>() == this) {
        _otherRouteKeyboard = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final restingPadding = widget.restingPadding;
    final keyboardHeight = _otherRouteKeyboard ? 0.0 : media.viewInsets.bottom;
    // 停靠位与 [_floatingComposer] 在键盘收起时使用的底边留白是同一个值：系统
    // 安全区之上留出底栏预留，无手势条时再补上与底栏一致的悬空间距；宽屏没有
    // 底栏预留也没有安全区时，沿用输入条的最小间距。
    final theme = context.zhixin;
    final restingBottom = restingPadding.bottom > 0
        ? restingPadding.bottom +
              (media.viewPadding.bottom == 0 ? theme.space.tight : 0.0)
        : theme.space.sm;
    return Padding(
      // 让位与键盘同一帧：用当帧高度，不取上一次的落点。
      // 在切栏动画外为侧栏和屏幕开孔留位，滑出的页面也不能画到侧栏下方。
      padding: EdgeInsets.only(
        left: restingPadding.left,
        right: restingPadding.right,
        bottom: keyboardHeight,
      ),
      child: KeyboardInsetScope(
        height: keyboardHeight,
        restingBottom: restingBottom,
        child: MediaQuery(
          // 键盘弹起时内容区结束在键盘上沿，底栏被键盘盖住，底部不再为安全区与
          // 底栏留空；动画过程中只有让位在变，这里的数据保持不变。
          data: media.copyWith(
            padding: EdgeInsets.only(
              top: restingPadding.top,
              bottom: keyboardHeight > 0 ? 0 : restingPadding.bottom,
            ),
            viewPadding: media.viewPadding.copyWith(left: 0, right: 0),
            viewInsets: EdgeInsets.zero,
          ),
          child: ClipRect(child: widget.child),
        ),
      ),
    );
  }
}

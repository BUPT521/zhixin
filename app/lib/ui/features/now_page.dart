import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/continue_service.dart';
import '../../application/context_service.dart';
import '../../application/focus_timer.dart';
import '../../domain/models/persona.dart';
import '../../domain/models/question.dart' show LearningRoundKind;
import '../../domain/models/study.dart';
import '../design/haptics.dart';
import '../design/keyboard_inset.dart';
import '../design/theme.dart';
import '../design/zhixin_header.dart' show PageWidthScope;
import '../design/zhixin_ticks.dart';
import '../design/zhixin_toast.dart';
import '../shared/failure_feedback.dart';
import '../shared/live_view.dart';
import '../shared/tab_aware_state.dart';
import '../shared/undo_feedback.dart';
import '../shared/workspace_widgets.dart';
import 'attachment_entry.dart';
import 'capture_entry.dart';
import 'focus_timer_sheet.dart';
import 'navigation.dart';
import 'now_greeting.dart';
import 'now_widgets.dart';
import 'persona_dialog.dart';

/// 今天：顶栏是当前人格与查找，一句只写今天该做之事的问候，下面依次是温故区、
/// 今日时间条、接着来与快到期的事项；输入条固定在底栏上方。
///
/// 温故区是首屏主体：到期题数决定大数字，十格与本轮已做数量只表示这一轮。
/// 一轮开始之后题号留在页面状态里，返回时按当前到期列表算出已做题数；跨过归属
/// 日自动作废。空库首屏换成三条起步动作，时间条、接着来与事项都不出现。
class NowPage extends StatefulWidget {
  const NowPage({
    super.key,
    required this.activeTab,
    this.tabIndex = 0,
    required this.onOpenLearning,
    required this.onOpenLearningRedo,
    required this.onOpenDiscussion,
    required this.onOpenPlan,
    required this.onOpenRecords,
    required this.onOpenMaterials,
    required this.onOpenDiscussions,
    this.onFirstRead,
  });

  /// 底栏当前栏的下标；页面自己监听，父级切栏时不再重建这一栏。
  final ValueListenable<int> activeTab;
  final int tabIndex;
  final Future<void> Function(String questionId) onOpenLearning;
  final Future<void> Function(String questionId) onOpenLearningRedo;
  final Future<void> Function(String conversationId) onOpenDiscussion;

  /// 打开全部事项页。
  final VoidCallback onOpenPlan;

  /// 学习库的题目页签。
  final VoidCallback onOpenRecords;

  /// 学习库的材料页签。
  final VoidCallback onOpenMaterials;

  /// 学习库的讨论页签。
  final VoidCallback onOpenDiscussions;

  /// 首页首读完成之后调用一次；底栏用它尽早放行其余栏目的预读。
  final VoidCallback? onFirstRead;

  @override
  State<NowPage> createState() => _NowPageState();
}

class _NowPageState extends State<NowPage>
    with
        TabAwareState<NowPage>,
        FailureReporting<NowPage>,
        WidgetsBindingObserver {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _scroll = ScrollController();
  bool _opening = false;

  /// 首页摘要的订阅：当前活动、继续入口与空库判断一次读回（ADR-0014）。
  ///
  /// 切到这一栏时才建立，之后常驻；跳去学习、讨论再回来不再手动重读。
  Stream<NowHome>? _stream;

  /// 还没有读到内容时读取失败：内容区留下说明与重试，不留一个空白的骨架。
  String? _loadFailure;

  /// 首读只通知一次；底栏据此放行其余栏目的预读。
  bool _firstReadReported = false;

  /// 当前启用的人格；为空表示未启用人格或清单读不出来，顶栏写“知新”。
  Persona? _persona;

  /// 应用根上唯一的专注计时；页面监听它来更新问候与专注按钮读数。
  FocusTimer? _focus;

  /// 账号快照是否已登录；还没读到时为空，不显示未登录说明。
  bool? _signedIn;

  /// 这一轮已经开始的题号（最多 10 个）与它所属的归属日起点。
  ///
  /// 返回今天页之后不再单独记账：当前到期列表里已经没有的题号就是做过的题。
  List<String> _roundIds = const [];
  DateTime? _roundDayStart;

  /// 底部悬浮输入条的净高度，供滚动列表底边距同步让位。
  final _composerClearance = ClearanceNotifier(56.0);

  @override
  ValueListenable<int>? get tabActiveListenable => widget.activeTab;

  @override
  int get tabIndex => widget.tabIndex;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = AppScope.of(context);
    final focus = scope.study.focus;
    if (!identical(focus, _focus)) {
      _focus?.removeListener(_onFocusTick);
      _focus = focus..addListener(_onFocusTick);
    }
    // 未显示的页面不提前订阅，也不在后台读；切到今天时再开始。
    if (_stream == null && isTabActive) _stream = _createStream();
    _syncPersona(rebuild: false);
    if (_persona == null && scope.dataReady) {
      unawaited(
        scope.settings.personas.load().then(
          (_) => _syncPersona(),
          onError: (Object _) {},
        ),
      );
    }
    if (_signedIn == null && scope.dataReady) _loadAccountState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focus?.removeListener(_onFocusTick);
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    _composerClearance.dispose();
    super.dispose();
  }

  /// 回到前台时重算一次问候：跨过时段或每日截止点之后，句子跟着换。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) setState(() {});
  }

  Stream<NowHome> _createStream() =>
      AppScope.of(context).study.continueLast.watchHome();

  /// 换一条新流：读取失败之后就地点重试走这里，写入之后的重读由数据层完成。
  void _retry() {
    setState(() {
      _loadFailure = null;
      _stream = _createStream();
    });
  }

  /// 新结果回来了：清掉上一次失败留下的说明，首读通知一次。
  void _onHome(NowHome _) {
    if (_loadFailure != null) setState(() => _loadFailure = null);
    if (_firstReadReported) return;
    _firstReadReported = true;
    widget.onFirstRead?.call();
  }

  void _onHomeError(Object error, StackTrace stack) {
    final message = reportFailure(
      error,
      stack,
      action: '读取今天页的学习安排',
      kind: 'now_read',
      kept: '屏幕上已经显示的内容保持不变',
      next: retryInline,
      show: (message) {
        if (mounted) setState(() => _loadFailure = message);
      },
    );
    if (message != null && mounted) showToast(context, message);
  }

  /// 切到这一栏时接着订阅；已经有的订阅常驻，切回来不重新读。
  @override
  void onTabBecameActive() {
    setState(() {
      _stream ??= _createStream();
      _persona = _activePersona;
    });
  }

  void _onFocusTick() {
    if (mounted) setState(() {});
  }

  /// 当前启用的对话风格；未启用时为空，顶栏写“知新”。
  Persona? get _activePersona => AppScope.of(context).settings.personas.active;

  /// 取一次当前风格；在设置或面板里修改后按最新状态重画顶栏。
  void _syncPersona({bool rebuild = true}) {
    if (!mounted) return;
    final next = _activePersona;
    if (next?.id == _persona?.id && next?.name == _persona?.name) return;
    if (rebuild) {
      setState(() => _persona = next);
    } else {
      _persona = next;
    }
  }

  /// 只读本机账号快照：未登录时在输入条上方写一句说明，读不到按已登录处理。
  void _loadAccountState() {
    final account = AppScope.of(context).accountServices.account;
    unawaited(
      account.snapshot().then((snapshot) {
        if (!mounted) return;
        if (_signedIn != snapshot.signedIn) {
          setState(() => _signedIn = snapshot.signedIn);
        }
      }, onError: (Object _) {}),
    );
  }

  Future<void> _openPersonaPage() async {
    await showPersonaStyleSheet(context);
    if (!mounted) return;
    _syncPersona();
  }

  Future<void> _openSearch() => openSearchPage(
    context,
    onOpenLearning: widget.onOpenLearning,
    onOpenLearningRedo: widget.onOpenLearningRedo,
    onOpenDiscussion: widget.onOpenDiscussion,
  );

  /// 输入条左边加号：先选图片或文件，再带着输入框里的文字进入新讨论。
  ///
  /// 取消就留在首页，输入框里的文字原样保留。
  Future<void> _pickForDiscussion() async {
    if (_opening) return;
    final choice = await chooseAttachment(context);
    if (choice == null || !mounted) return;
    switch (choice) {
      case PhotoAttachment(:final source):
        await _newDiscussion(imageSource: source);
      case DocumentAttachment():
        await _newDiscussionWithDocument();
    }
  }

  /// 加号里选文件：文件先存成材料并带入这次提问，再带着草稿进入新讨论。
  Future<void> _newDiscussionWithDocument() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final imported = await importDocumentAttachment(context);
      if (imported == null || !mounted) return;
      final text = _input.text;
      FocusManager.instance.primaryFocus?.unfocus();
      await openNewDiscussion(
        context,
        initialText: text,
        onSubmitted: () {
          if (mounted) _input.clear();
        },
      );
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  /// 新讨论带着首页输入框的文字与图片进入；首条消息写进记录之后首页才清空。
  ///
  /// 没有发送就退回首页时草稿仍在，用户不必重写已经想好的问题。
  Future<void> _newDiscussion({
    ImageSource? imageSource,
    bool autoSend = true,
  }) async {
    if (_opening) return;
    final text = _input.text;
    final photos = <XFile>[];
    if (imageSource != null) {
      setState(() => _opening = true);
      try {
        final picked = await pickQuestionImage(context, imageSource);
        if (picked == null || !mounted) return;
        photos.add(picked);
      } catch (error) {
        if (!mounted) return;
        showToast(context, captureErrorText(error));
        return;
      } finally {
        if (mounted) setState(() => _opening = false);
      }
    }
    if (!mounted) return;
    setState(() => _opening = true);
    FocusManager.instance.primaryFocus?.unfocus();
    await openNewDiscussion(
      context,
      initialText: text,
      initialImages: photos,
      autoSend: autoSend,
      onSubmitted: () {
        if (mounted) _input.clear();
      },
    );
    if (mounted) setState(() => _opening = false);
  }

  /// 输入条发送：有字时带着字开新讨论；空着时只把焦点放回输入框。
  void _sendFromComposer() {
    if (_opening) return;
    if (_input.text.trim().isEmpty) {
      _inputFocus.requestFocus();
      return;
    }
    unawaited(_newDiscussion());
  }

  /// 空库首屏的“直接问一个问题”：焦点落到输入条。
  void _focusComposer() {
    _inputFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final focus = _focus;
    final focusing = focus?.isActive ?? false;
    final focusPending = focus?.needsConfirmation ?? false;
    final focusElapsed = focus?.elapsed ?? Duration.zero;
    final persona = _persona;
    final name = persona?.name.trim() ?? '';
    final label = name.isEmpty
        ? '知新'
        : name.length <= 8
        ? name
        : '${name.substring(0, 8)}…';
    final bounded = TabScaffold.hasShortBody(context);
    final content = LiveView<NowHome>(
      stream: _stream,
      onData: _onHome,
      onError: _onHomeError,
      builder: (context, home, loading) => _homeBody(
        context,
        theme,
        home,
        bounded: bounded,
        loading: loading,
        focusing: focusing,
        focusPending: focusPending,
        focusElapsed: focusElapsed,
      ),
    );
    final composer = _floatingComposer(context, theme, bounded: bounded);
    return LayoutBuilder(
      builder: (context, constraints) {
        // 横屏键盘弹起后可能只剩一行输入区，优先保留编辑和发送操作。
        final hideHeader =
            bounded &&
            constraints.maxHeight < MediaQuery.sizeOf(context).height &&
            constraints.maxHeight - MediaQuery.paddingOf(context).vertical <
                150;
        return ColoredBox(
          color: theme.colors.surface,
          // 平板横屏按两栏排，放宽到 [dashboardMaxWidth]，不在 720 里挤两栏、
          // 两边各空出两百多点。
          child: PageWidthScope(
            maxWidth: dashboardMaxWidth,
            child: TabScaffold(
              primaryScrollController: _scroll,
              header: hideHeader
                  ? null
                  : NowHeader(
                      personaLabel: label,
                      personaIcon: persona == null
                          ? FLucideIcons.sprout
                          : _builtinPersonaIcon(persona.id),
                      onPersona: _openPersonaPage,
                      onSearch: _openSearch,
                    ),
              child: PageWidth(
                // 矮窗口按输入区实际高度分配剩余空间，滚动和点击都止于输入区上沿。
                child: bounded
                    ? SafeArea(
                        bottom: false,
                        child: Column(
                          children: [
                            Expanded(child: content),
                            composer,
                          ],
                        ),
                      )
                    : Stack(
                        children: [
                          Positioned.fill(child: content),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: composer,
                          ),
                        ],
                      ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 四个内置人格各一枚图标；自定义人格返回空，头像改用名字第一个字。
  static IconData? _builtinPersonaIcon(String id) => switch (id) {
    'calm-teacher' => FLucideIcons.heartHandshake,
    'brief-coach' => FLucideIcons.zap,
    'socratic-guide' => FLucideIcons.messageCircleQuestionMark,
    'outline-reviewer' => FLucideIcons.listTree,
    _ => null,
  };

  /// 一屏内容：问候、温故区、今日时间条、接着来与快到期的事项。
  Widget _homeBody(
    BuildContext context,
    ZhixinTheme theme,
    NowHome? home, {
    required bool bounded,
    required bool loading,
    required bool focusing,
    required bool focusPending,
    required Duration focusElapsed,
  }) {
    final failed = _loadFailure != null && loading;
    final now = AppScope.of(context).clock();
    final activity = home?.activity;
    final roundIds = _activeRoundIds(activity);
    final greeting = nowGreeting(
      home,
      now,
      failed: failed,
      focusing: focusing,
      focusPending: focusPending,
      focusElapsed: focusElapsed,
      roundQuestionIds: roundIds,
    );
    final body = <Widget>[
      Text(
        greeting,
        key: const ValueKey('now-greeting'),
        style: theme.text.bodyLarge.copyWith(
          fontSize: 16,
          height: 1.5,
          color: theme.colors.onSurfaceVariant,
        ),
      ),
      SizedBox(height: MediaQuery.sizeOf(context).height < 480 ? 10 : 26),
      if (home == null && !failed)
        const NowSkeleton()
      else if (failed)
        InlineNotice(
          key: const ValueKey('now-load-failure'),
          message: _loadFailure!,
          onRetry: _retry,
          margin: EdgeInsets.zero,
        )
      else if (home!.libraryEmpty)
        _starterSection(theme)
      else
        _todayContent(theme, home, now, roundIds),
    ];
    final sliver = SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: body,
      ),
    );
    return CustomScrollView(
      key: const PageStorageKey('now-scroll'),
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        if (bounded)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              nowPageInset,
              4,
              nowPageInset,
              12,
            ),
            sliver: sliver,
          )
        else
          ValueListenableBuilder<double>(
            valueListenable: _composerClearance,
            builder: (context, composerHeight, child) => SliverPadding(
              padding: EdgeInsets.fromLTRB(
                nowPageInset,
                MediaQuery.paddingOf(context).top + 4,
                nowPageInset,
                MediaQuery.paddingOf(context).bottom + composerHeight + 24,
              ),
              sliver: child,
            ),
            child: sliver,
          ),
      ],
    );
  }

  /// 当前有效的本轮题号：跨过归属日之后上一轮的题号不再算数。
  List<String> _activeRoundIds(NowActivity? activity) {
    if (_roundIds.isEmpty) return const [];
    final current = activity?.dayStart;
    final started = _roundDayStart;
    if (current == null || started == null) return _roundIds;
    if (current.microsecondsSinceEpoch != started.microsecondsSinceEpoch) {
      return const [];
    }
    return _roundIds;
  }

  /// 横屏双栏让温故和时间条并排，宽竖屏仍将两者放在左栏，窄屏按原顺序单栏。
  Widget _todayContent(
    ZhixinTheme theme,
    NowHome home,
    DateTime now,
    List<String> roundIds,
  ) {
    final activity = home.activity;
    final entries = home.continueEntries.take(3).toList(growable: false);
    final upcoming = activity.upcomingItems.take(3).toList(growable: false);
    final left = Column(
      key: const ValueKey('now-column-left'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _reviewSection(theme, home, roundIds),
        const SizedBox(height: 26),
        _timeSection(theme, activity, now),
      ],
    );
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final right = <Widget>[
      if (landscape)
        _timeSection(theme, activity, now)
      else if (entries.isNotEmpty)
        _continueSection(theme, entries, roundIds, now),
      if ((landscape || entries.isNotEmpty) && upcoming.isNotEmpty)
        const _BlockRule(),
      if (upcoming.isNotEmpty) _upcomingSection(theme, upcoming, activity, now),
    ];
    // 手机横屏只有三百来点高、六百多点宽：单栏一屏只看得到温故，时间条与事项
    // 全在折叠线下，按宽屏分两栏才能一眼看全。
    final shortLandscape = landscape && TabScaffold.hasShortBody(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= nowWideBreakpoint - 2 * nowPageInset ||
            (shortLandscape &&
                constraints.maxWidth >= nowLandscapeSplitWidth)) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: !landscape
                    ? left
                    : Column(
                        key: const ValueKey('now-column-left'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _reviewSection(theme, home, roundIds),
                          if (entries.isNotEmpty) const _BlockRule(),
                          if (entries.isNotEmpty)
                            _continueSection(theme, entries, roundIds, now),
                        ],
                      ),
              ),
              const SizedBox(width: 36),
              Expanded(
                child: Column(
                  key: const ValueKey('now-column-right'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: right,
                ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            left,
            if (entries.isNotEmpty) const _BlockRule(),
            if (entries.isNotEmpty)
              _continueSection(theme, entries, roundIds, now),
            if (upcoming.isNotEmpty) const _BlockRule(),
            if (upcoming.isNotEmpty)
              _upcomingSection(theme, upcoming, activity, now),
          ],
        );
      },
    );
  }

  /// 温故区：大数字是此刻到期题数，右侧十格只表示这一轮。
  Widget _reviewSection(
    ZhixinTheme theme,
    NowHome home,
    List<String> roundIds,
  ) {
    final due = home.activity.dueQuestions;
    final dueCount = due.length;
    final dueIds = {for (final question in due) question.id};
    final remaining = [
      for (final id in roundIds)
        if (dueIds.contains(id)) id,
    ];
    final hasRound = roundIds.isNotEmpty;
    final done = hasRound ? roundIds.length - remaining.length : 0;
    final String actionLabel;
    final VoidCallback action;
    if (dueCount == 0) {
      actionLabel = '主动抽查';
      action = () => unawaited(_startActiveReview());
    } else if (!hasRound) {
      actionLabel = '开始这一轮';
      action = () => unawaited(_openDailyRound(home, roundIds));
    } else if (remaining.isNotEmpty) {
      actionLabel = '继续这一轮';
      action = () => unawaited(_openDailyRound(home, roundIds));
    } else {
      actionLabel = '再来一轮';
      action = () => unawaited(_openDailyRound(home, roundIds));
    }
    final colors = theme.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const NowSectionHeader(title: '温故', meta: '每轮 10 题'),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, constraints) {
            // 窄屏上十格收窄到 14 宽：大数字与“今天的复习做完了”都放得下。
            final tickWidth = constraints.maxWidth < 380 ? 14.0 : 20.0;
            final hero = dueCount > 0
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        '$dueCount',
                        key: const ValueKey('now-review-count'),
                        style: theme.text.figures.copyWith(
                          fontSize: 72,
                          fontWeight: FontWeight.w300,
                          height: 1,
                          letterSpacing: -2,
                          color: colors.onSurface,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          '道待复习',
                          style: theme.text.bodyMedium.copyWith(
                            fontSize: 15,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  )
                : Text(
                    '今天的复习做完了',
                    key: const ValueKey('now-review-count'),
                    style: theme.text.titleLarge.copyWith(
                      fontSize: 21,
                      fontWeight: FontWeight.w500,
                      height: 1.25,
                      color: colors.onSurface,
                    ),
                  );
            return Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.bottomStart,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.bottomStart,
                      child: hero,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    ZhixinReviewTicks(
                      done: done.clamp(0, 10),
                      total: 10,
                      width: tickWidth,
                      height: 8,
                      gap: 3,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '本轮 $done / 10',
                      key: const ValueKey('now-review-progress'),
                      style: theme.text.bodySmall.copyWith(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                        fontFeatures: theme.text.figures.fontFeatures,
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: NowPrimaryButton(
                key: const ValueKey('now-review-primary'),
                label: actionLabel,
                onPressed: action,
              ),
            ),
            const SizedBox(width: 10),
            NowFocusButton(
              key: const ValueKey('now-focus-entry'),
              active: _focus?.isActive ?? false,
              pending: _focus?.needsConfirmation ?? false,
              elapsed: _focus?.elapsed ?? Duration.zero,
              onPressed: () => showFocusTimerSheet(context),
            ),
          ],
        ),
      ],
    );
  }

  /// 每日一轮：首次从当前到期列表取前 10 个；中途保留整轮题号并从第一道
  /// 未做题开始；再来一轮重取。
  Future<void> _openDailyRound(NowHome home, List<String> roundIds) async {
    final due = home.activity.dueQuestions;
    if (due.isEmpty) return;
    final dueIds = {for (final question in due) question.id};
    final remaining = [
      for (final id in roundIds)
        if (dueIds.contains(id)) id,
    ];
    final bool continuing = roundIds.isNotEmpty && remaining.isNotEmpty;
    final queue = continuing
        ? roundIds
        : [for (final question in due.take(10)) question.id];
    if (queue.isEmpty || !mounted) return;
    final startIndex = continuing ? queue.indexOf(remaining.first) : 0;
    setState(() {
      _roundIds = queue;
      _roundDayStart = home.activity.dayStart;
    });
    await openReviewRound(
      context,
      queue,
      kind: LearningRoundKind.daily,
      startIndex: startIndex,
    );
  }

  /// 主动抽查：先选目标与知识点，再按现有查询取题；空结果给一句提示。
  Future<void> _startActiveReview() async {
    final selection = await showNowActiveReviewSheet(context);
    if (selection == null || !mounted) return;
    final learning = AppScope.of(context).chat.learning;
    final List<String> ids;
    try {
      ids = await learning.activeReviewIds(
        goalId: selection.goalId,
        tagIds: selection.tagIds,
      );
    } catch (error, stack) {
      if (mounted) {
        showFailureToast(
          context,
          error,
          stack,
          action: '准备主动抽查',
          kind: 'active_review_read',
          kept: '题目没有变化',
          next: retryAgain,
        );
      }
      return;
    }
    if (!mounted) return;
    if (ids.isEmpty) {
      showToast(context, '没有符合条件的题目，换个目标或标签再试。');
      return;
    }
    await openReviewRound(context, ids, kind: LearningRoundKind.active);
  }

  /// 今日时间条：标题、右侧总分钟，下面按真实时段画出三种学习记录。
  Widget _timeSection(ZhixinTheme theme, NowActivity activity, DateTime now) {
    final minutes = (activity.todayStudySeconds / 60).ceil();
    final dayStart =
        activity.dayStart ?? DateTime(now.year, now.month, now.day);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '今日投入',
                style: theme.text.bodySmall.copyWith(
                  fontSize: 13,
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ),
            Text(
              '$minutes 分钟',
              key: const ValueKey('now-study-time'),
              style: theme.text.figures.copyWith(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: theme.colors.onSurface,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ZhixinStudyTimeBar(
          logs: activity.todayLogs,
          dayStart: dayStart,
          now: now,
        ),
      ],
    );
  }

  /// 接着来：最多三行按最近时间混排，无条目时整节不出现。
  Widget _continueSection(
    ZhixinTheme theme,
    List<ContinueEntry> entries,
    List<String> roundIds,
    DateTime now,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const NowSectionHeader(title: '接着来'),
        const SizedBox(height: 2),
        for (var index = 0; index < entries.length; index++) ...[
          if (index > 0) _rowDivider(theme),
          _continueRow(theme, entries[index], roundIds, now),
        ],
      ],
    );
  }

  Widget _continueRow(
    ZhixinTheme theme,
    ContinueEntry entry,
    List<String> roundIds,
    DateTime now,
  ) {
    switch (entry) {
      case DraftContinueEntry():
        final index = roundIds.indexOf(entry.questionId);
        return NowContinueRow(
          key: ValueKey('now-continue-draft-${entry.questionId}'),
          barColor: theme.colors.attention,
          title: entry.title,
          meta: [
            if (index >= 0) '本轮第 ${index + 1} 题',
            nowRelativeTime(entry.updatedAt, now),
          ],
          trailing: '草稿未提交',
          trailingColor: theme.colors.attention,
          onPressed: () => unawaited(_openDraft(entry, roundIds)),
        );
      case MaterialContinueEntry():
        final total = entry.totalPages;
        return NowContinueRow(
          key: ValueKey('now-continue-material-${entry.materialId}'),
          barColor: theme.colors.primary,
          title: entry.title,
          meta: [_readMeta(entry.lastReadAt, now)],
          trailing: total > 0
              ? '第 ${entry.pageNo} / $total 页'
              : '第 ${entry.pageNo} 页',
          onPressed: () => unawaited(
            openMaterial(context, entry.materialId, pageNo: entry.pageNo),
          ),
        );
      case ConversationContinueEntry(:final record):
        final time = record.lastMessageAt ?? record.updatedAt;
        return NowContinueRow(
          key: ValueKey('now-continue-discussion-${record.id}'),
          barColor: theme.colors.primarySoft,
          title: nowEntryTitle(entry),
          meta: [
            '${record.questionCount} 道题',
            if (time != null) nowRelativeTime(time, now),
          ],
          trailing: '讨论',
          onPressed: () => unawaited(openDiscussion(context, record.id)),
        );
    }
  }

  /// 材料续读的次行：“昨天读到”“2 小时前读过”“12月15日读到”。
  static String _readMeta(DateTime at, DateTime now) {
    final relative = nowRelativeTime(at, now);
    if (relative == '昨天') return '昨天读到';
    if (relative == '刚刚') return '刚刚读过';
    if (relative.endsWith('前')) return '$relative读过';
    return '$relative读到';
  }

  /// 草稿点按进入题目页；在本轮队列里按每日复习，其它按普通复习。
  Future<void> _openDraft(
    DraftContinueEntry entry,
    List<String> roundIds,
  ) async {
    final index = roundIds.indexOf(entry.questionId);
    final inDailyRound = index >= 0;
    await openLearning(
      context,
      entry.questionId,
      reviewMode: true,
      reviewKind: inDailyRound ? LearningRoundKind.daily : null,
      reviewQueue: inDailyRound ? roundIds : null,
      reviewIndex: inDailyRound ? index : 0,
    );
  }

  /// 快到期的事项：最多三条，圆圈完成并出撤销提示，右侧入口进全部事项。
  Widget _upcomingSection(
    ZhixinTheme theme,
    List<PlanItem> items,
    NowActivity activity,
    DateTime now,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NowSectionHeader(
          title: '快到期的事项',
          action: NowTextLink(
            key: const ValueKey('now-all-items'),
            label: '全部事项',
            onPressed: widget.onOpenPlan,
          ),
        ),
        const SizedBox(height: 2),
        for (var index = 0; index < items.length; index++) ...[
          if (index > 0) _rowDivider(theme),
          _planRow(theme, items[index], activity, now),
        ],
      ],
    );
  }

  Widget _planRow(
    ZhixinTheme theme,
    PlanItem item,
    NowActivity activity,
    DateTime now,
  ) {
    final due = item.dueAt!;
    final overdue = nowDueOverdue(due, now);
    final goalName = item.goalId == null
        ? null
        : activity.goalNames[item.goalId];
    final meta = <String>[
      if (goalName != null && goalName.trim().isNotEmpty) goalName.trim(),
      if ((item.estimatedMinutes ?? 0) > 0) '预计 ${item.estimatedMinutes} 分钟',
    ];
    return NowPlanRow(
      key: ValueKey('now-plan-item-${item.id}'),
      completeKey: ValueKey('now-plan-complete-${item.id}'),
      title: item.title,
      meta: meta,
      dueLabel: nowDueLabel(due, now),
      overdue: overdue,
      onComplete: () => unawaited(_completeItem(item)),
      onPressed: () => unawaited(openPlanDetail(context, item.id)),
    );
  }

  Future<void> _completeItem(PlanItem item) async {
    try {
      final result = await AppScope.of(context).study.plan
          .setStatus(item.id, PlanItemStatus.done);
      if (!mounted) return;
      if (!result.changed) {
        final reason = result.skippedReason;
        if (reason != null && reason.isNotEmpty) showToast(context, reason);
        return;
      }
      ZhixinHaptics.medium();
      final receiptId = result.receiptId;
      if (receiptId == null) {
        showToast(context, '已完成「${item.title}」');
        return;
      }
      showActionToast(
        context,
        '已完成「${item.title}」',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, receiptId),
      );
    } catch (error, stack) {
      if (!mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '完成学习事项',
        kind: 'plan_item_status',
        kept: '事项还在今天页里',
        next: retryAgain,
      );
    }
  }

  Widget _rowDivider(ZhixinTheme theme) =>
      Divider(height: 1, thickness: 1, color: theme.colors.outlineVariant);

  /// 空库首屏：三行起步动作，时间条、接着来与事项都不出现。
  Widget _starterSection(ZhixinTheme theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const NowSectionHeader(title: '先做一件事'),
        const SizedBox(height: 8),
        NowStarterTile(
          key: const ValueKey('now-start-photo'),
          icon: FLucideIcons.camera,
          title: '拍一道题',
          subtitle: '框出题目，收进题库后就能复习',
          onPressed: _opening
              ? null
              : () =>
                    unawaited(_newDiscussion(imageSource: ImageSource.camera)),
        ),
        const SizedBox(height: 10),
        NowStarterTile(
          key: const ValueKey('now-start-import'),
          icon: FLucideIcons.fileText,
          title: '导入一份讲义',
          subtitle: 'PDF、Word、Markdown 或纯文本',
          onPressed: widget.onOpenMaterials,
        ),
        const SizedBox(height: 10),
        NowStarterTile(
          key: const ValueKey('now-start-ask'),
          icon: FLucideIcons.messageCircle,
          title: '直接问一个问题',
          subtitle: '在下面的输入框里打字就行',
          onPressed: _focusComposer,
        ),
      ],
    );
  }

  /// 悬浮在底栏上方的提问输入条：停靠在底栏上方，键盘进入它的停靠范围后贴着
  /// 键盘上沿升起，收起时回到停靠位就停住。
  Widget _floatingComposer(
    BuildContext context,
    ZhixinTheme theme, {
    required bool bounded,
  }) {
    return _KeyboardRidingComposer(
      activeTab: widget.activeTab,
      tabIndex: widget.tabIndex,
      onHeightChanged: _composerClearance.report,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_signedIn == false)
            Padding(
              padding: const EdgeInsets.only(left: 4, right: 4, bottom: 8),
              child: Text(
                '未登录，提问会先保存，登录后发送',
                key: const ValueKey('now-signed-out-note'),
                textAlign: TextAlign.center,
                style: theme.text.bodySmall.copyWith(
                  fontSize: 12,
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ),
          NowComposerBar(
            compact: bounded,
            controller: _input,
            focusNode: _inputFocus,
            busy: _opening,
            onSend: _sendFromComposer,
            onAdd: _pickForDiscussion,
            onCamera: () =>
                unawaited(_newDiscussion(imageSource: ImageSource.camera)),
          ),
        ],
      ),
    );
  }
}

/// 首页输入条在键盘起落时的纵向定位。
///
/// 输入条底边以静息时的停靠位为上限向键盘靠拢：键盘上沿还低于停靠位时留在原位，
/// 进入最小间距后贴着键盘上沿一起升降。这样键盘抬起时不会先把输入条拉到
/// 下半屏，收起时也在回到原位后就停住，不会沉到屏幕底边再跳回停靠位。
class _KeyboardRidingComposer extends StatelessWidget {
  const _KeyboardRidingComposer({
    required this.activeTab,
    required this.tabIndex,
    required this.onHeightChanged,
    required this.child,
  });

  final ValueListenable<int> activeTab;
  final int tabIndex;
  final ValueChanged<double> onHeightChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = KeyboardInsetScope.maybeOf(context);
    final media = MediaQuery.of(context);
    final keyboardHeight = scope?.height ?? media.viewInsets.bottom;
    final restingBottom = scope?.restingBottom ?? media.padding.bottom;
    final gap = context.zhixin.space.sm;
    final bottomInset = math.max(restingBottom - keyboardHeight, gap);
    final extraAboveSafe = math.max(
      0.0,
      (keyboardHeight + bottomInset) -
          math.max(media.viewPadding.bottom, keyboardHeight),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(nowPageInset, 0, nowPageInset, bottomInset),
      child: ValueListenableBuilder<int>(
        valueListenable: activeTab,
        builder: (context, active, child) => ZhixinToastClearance(
          active: active == tabIndex,
          ridesAboveKeyboard: true,
          includesBottomPadding: false,
          extraClearanceAboveSafe: extraAboveSafe,
          onHeightChanged: onHeightChanged,
          child: child!,
        ),
        child: child,
      ),
    );
  }
}

/// 区块之间的细线：上下各留 28，不画卡片外框。
class _BlockRule extends StatelessWidget {
  const _BlockRule();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: nowBlockGap),
      child: SizedBox(
        height: 1,
        child: ColoredBox(color: context.zhixin.colors.outlineVariant),
      ),
    );
  }
}

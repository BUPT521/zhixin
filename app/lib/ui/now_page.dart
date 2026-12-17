import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../application/focus_timer.dart';
import '../application/context_service.dart';
import '../application/continue_service.dart';
import '../domain/models/persona.dart';
import '../domain/models/question.dart';
import '../domain/models/study.dart';
import '../domain/rules/time_format.dart';
import 'attachment_entry.dart';
import 'capture_entry.dart';
import 'discussion_activity.dart';
import 'dot_paper_background.dart';
import 'failure_feedback.dart';
import 'format.dart';
import 'focus_timer_sheet.dart';
import 'live_view.dart';
import 'navigation.dart';
import 'now_greeting.dart';
import 'now_widgets.dart';
import 'persona_dialog.dart';
import 'tab_aware_state.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_composer.dart';
import 'zhixin_toast.dart';

/// 首页“现在”：顶栏是当前人格，下面一句按时间和进度生成的问候，再下面一张或
/// 几张气泡卡，输入条固定悬浮在底栏上方。
///
/// “接下来”与“上次停在这几处”的数据不变，只是从分区标题加卡片改成写在气泡卡里
/// 的建议行；没有待办时气泡卡 A 不出现，空库时起步建议紧跟问候。新问题与继续学习
/// 各有入口，首页不再隐式续接上一条讨论。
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
    this.onFirstRead,
  });

  /// 底栏当前栏的下标；页面自己监听，父级切栏时不再重建这一栏。
  final ValueListenable<int> activeTab;
  final int tabIndex;
  final Future<void> Function(String questionId) onOpenLearning;
  final Future<void> Function(String questionId) onOpenLearningRedo;
  final Future<void> Function(String conversationId) onOpenDiscussion;
  final VoidCallback onOpenPlan;
  final VoidCallback onOpenRecords;
  final VoidCallback onOpenMaterials;

  /// 首页首读完成之后调用一次；底栏用它尽早放行其余三栏的预读。
  final VoidCallback? onFirstRead;

  @override
  State<NowPage> createState() => _NowPageState();
}

class _NowPageState extends State<NowPage>
    with
        TabAwareState<NowPage>,
        FailureReporting<NowPage>,
        WidgetsBindingObserver,
        SingleTickerProviderStateMixin {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _opening = false;

  /// 首页顶部摘要的订阅：当前活动与继续入口一次读回（ADR-0014）。
  ///
  /// 切到这一栏时才建立，之后常驻；跳去学习、讨论再回来不再手动重读。
  Stream<NowHome>? _stream;

  /// 还没有读到内容时读取失败：内容区留下说明与重试，不留一个空白的骨架。
  String? _loadFailure;

  /// 首读只通知一次；底栏据此放行其余三栏的预读。
  bool _firstReadReported = false;

  /// 最近一次非空活动：活动清空时在收起动画期间保留旧内容，播完再移出树。
  NowActivity? _lastActivity;

  /// 当前启用的人格；为空表示未启用人格或清单读不出来，顶栏写“知新”。
  Persona? _persona;

  /// 首读完成时问候与各张卡依次淡入，只播一次。
  late final AnimationController _reveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );
  bool _revealPlayed = false;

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
    DiscussionActivity.generating.removeListener(repaintOnGeneratingChanged);
    DiscussionActivity.generating.addListener(repaintOnGeneratingChanged);
    // 未显示的页面不提前订阅，也不在后台读；切到首页时再开始。
    final scope = AppScope.of(context);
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
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DiscussionActivity.generating.removeListener(repaintOnGeneratingChanged);
    _reveal.dispose();
    _input.dispose();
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

  /// 新结果回来了：清掉上一次失败留下的说明，播一次首读的进入动画。
  void _onHome(NowHome _) {
    if (_loadFailure != null) setState(() => _loadFailure = null);
    if (!_revealPlayed) {
      _revealPlayed = true;
      if (context.reduceMotion) {
        _reveal.value = 1;
      } else {
        _reveal.forward(from: 0);
      }
    }
    if (_firstReadReported) return;
    _firstReadReported = true;
    widget.onFirstRead?.call();
  }

  void _onHomeError(Object error, StackTrace stack) {
    final message = reportFailure(
      error,
      stack,
      action: '读取首页的学习安排',
      kind: 'now_read',
      kept: '屏幕上已经显示的内容保持不变',
      next: retryInline,
      show: (message) => _loadFailure = message,
    );
    if (message != null) showToast(context, message);
  }

  /// 切到这一栏时接着订阅；已经有的订阅常驻，切回来不重新读。
  @override
  void onTabBecameActive() {
    setState(() {
      _stream ??= _createStream();
      _persona = _activePersona;
    });
  }

  /// 当前启用的对话风格；未启用时为空，胶囊写“知新”。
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

  Future<void> _openPersonaPage() async {
    await showPersonaStyleSheet(context);
    if (!mounted) return;
    _syncPersona();
  }

  Future<void> _openSearch() => openRecordsSearch(
    context,
    onOpenLearning: widget.onOpenLearning,
    onOpenLearningRedo: widget.onOpenLearningRedo,
    onOpenDiscussion: widget.onOpenDiscussion,
  );

  /// 首页添加内容：先选图片或文件，再带着首页输入框里的文字进入新讨论。
  ///
  /// 取消就留在首页，输入框里的文字原样保留。如果先进页面再取图，取消之后
  /// 文字已经随着页面打开过，退回首页时原稿就没了。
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

  /// 首页添加文件：文件先存成材料并带入这次提问，再带着草稿进入新讨论。
  ///
  /// 文件没有存成材料时留在首页，草稿不清；存好之后讨论页顶部显示“已加入
  /// 1 条来源”，发送这一条时回答按页读到，发送后自动清除。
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

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return TabScaffold(
      primaryScrollController: _scroll,
      header: NowHeader(
        onNew: _opening ? null : () => _newDiscussion(autoSend: false),
        onSearch: _openSearch,
      ),
      child: PageWidth(
        child: Stack(
          children: [
            // 点阵纸只在内容区最底下铺一层，滚动时内容像在纸上滑过。
            const Positioned.fill(child: DotPaperBackground()),
            Positioned.fill(
              child: LiveView<NowHome>(
                stream: _stream,
                onData: _onHome,
                onError: _onHomeError,
                builder: (context, home, loading) =>
                    _homeBody(context, theme, home, loading: loading),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _floatingComposer(context, theme),
            ),
          ],
        ),
      ),
    );
  }

  /// 顶栏下方的人格介绍：头像与名字。首页不再把人格收进顶栏胶囊，头像给这一页
  /// 一个“谁在说话”的开头，名字仍点开人格页。
  Widget _personaIntro() {
    final persona = _persona;
    final name = persona?.name.trim() ?? '';
    final label = name.isEmpty
        ? '知新'
        : name.length <= 8
        ? name
        : '${name.substring(0, 8)}…';
    return NowPersonaIntro(
      label: label,
      icon: persona == null ? null : _builtinPersonaIcon(persona.id),
      sprout: persona == null,
      onPressed: _openPersonaPage,
    );
  }

  /// 四个内置人格各一枚图标；自定义人格返回空，胶囊改用名字第一个字。
  static IconData? _builtinPersonaIcon(String id) => switch (id) {
    'calm-teacher' => FLucideIcons.heartHandshake,
    'brief-coach' => FLucideIcons.zap,
    'socratic-guide' => FLucideIcons.messageCircleQuestionMark,
    'outline-reviewer' => FLucideIcons.listTree,
    _ => null,
  };

  /// 一屏内容：日期戳、问候、待办、继续入口与起步建议，输入条固定悬浮在底栏上方。
  ///
  /// 首读时问候照常显示，下面一张与真卡同外框的骨架；读取失败时说明占住继续
  /// 入口的位置，起步建议与输入条照常可用（ADR-0014）。
  Widget _homeBody(
    BuildContext context,
    ZhixinTheme theme,
    NowHome? home, {
    required bool loading,
  }) {
    final failed = _loadFailure != null && loading;
    final now = AppScope.of(context).clock();
    final entries = home?.continueEntries ?? const <ContinueEntry>[];
    final pending = home?.activity.pending;
    if (pending != null) _lastActivity = home!.activity;
    final displayed = pending != null
        ? home!.activity
        : (_lastActivity ?? home?.activity);
    final greeting = nowGreeting(home, now, failed: failed);
    final greetingText = Text(
      greeting,
      key: ValueKey(greeting),
      textAlign: TextAlign.center,
      style: theme.text.bodyLarge.copyWith(
        fontWeight: FontWeight.w500,
        height: 1.55,
      ),
    );

    final children = <Widget>[
      // 头像与名字先于问候出现，首页读起来是搭子先开口；名字点开人格页。
      // 头像与两枚玻璃入口落在同一带：内容从状态栏下方就开始排，头像比 44 的
      // 按钮高出一截，顶缘高过左右两枚图标。
      Padding(
        padding: EdgeInsets.only(bottom: theme.space.sm),
        child: Center(child: _personaIntro()),
      ),
      // 日期戳给下面那句问候一个时间锚点，读的人知道“今天”是哪天。
      Padding(
        padding: EdgeInsets.symmetric(vertical: theme.space.sm),
        child: Text(
          nowDateStamp(now),
          textAlign: TextAlign.center,
          style: theme.text.labelMedium.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
      ),
      NowBubble(
        key: const ValueKey('now-greeting'),
        highlight: true,
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.xl,
          vertical: theme.space.md + 2,
        ),
        child: context.reduceMotion
            ? greetingText
            : AnimatedSize(
                alignment: Alignment.topCenter,
                duration: theme.motion.standard,
                curve: theme.motion.move,
                child: AnimatedSwitcher(
                  // 首读回来时第二句才拼得出来：整句淡入，不逐字打出来。
                  duration: theme.motion.standard,
                  switchInCurve: theme.motion.enter,
                  switchOutCurve: theme.motion.exit,
                  child: greetingText,
                ),
              ),
      ),
    ];

    var index = 0;
    void addCard(Widget card) {
      children.add(
        Padding(
          padding: EdgeInsets.only(top: theme.space.md),
          child: _revealChild(index++, card),
        ),
      );
    }

    if (loading && !failed) {
      addCard(_skeletonBubble(theme));
    } else {
      if (displayed != null) {
        addCard(_studyBubble(theme, displayed));
      }
      if (displayed?.pending != null) {
        addCard(
          ExpandReveal(
            visible: pending != null,
            animateOnInit: _revealPlayed && _reveal.value >= 1,
            child: _activityBubble(theme, displayed!.pending!),
          ),
        );
      }
      if (failed) {
        addCard(
          InlineNotice(
            message: _loadFailure!,
            onRetry: _retry,
            margin: EdgeInsets.zero,
          ),
        );
      } else if (entries.isNotEmpty) {
        addCard(_continueBubble(theme, entries));
      }
      addCard(_startBubble(theme));
    }

    return CustomScrollView(
      key: const PageStorageKey('now-scroll'),
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        ValueListenableBuilder<double>(
          valueListenable: _composerClearance,
          builder: (context, composerHeight, child) => SliverPadding(
            // 底部让出底栏与悬浮输入条的高度；左右留白统一取版心，气泡卡与
            // 顶栏、输入条的边界对齐。顶部不从顶栏下方起算：头像要压进顶栏
            // 这一带，中心与两侧按钮对齐。
            padding: theme.space.scrollInsets(
              context,
              top: MediaQuery.viewPaddingOf(context).top + NowHeader.avatarTop,
              bottom: theme.space.page + composerHeight,
              includeTop: false,
              includeBottom: true,
            ),
            sliver: child,
          ),
          child: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ],
    );
  }

  /// 气泡卡：学习计时与统计。今日到期数与今日、本周累计时长写在卡里，专注
  /// 与到期复习各给一个入口（02 第 2.1 节）。
  /// 到期数为零时的主动复习：按目标与标签交集筛选，包含已掌握题。
  Future<void> _startActiveReview() async {
    final ids = await AppScope.of(context).chat.learning.activeReviewIds();
    if (!mounted) return;
    if (ids.isEmpty) {
      showToast(context, '还没有可复习的题目，先去题库加几道题。');
      return;
    }
    await openReviewRound(context, ids);
  }

  Widget _studyBubble(ZhixinTheme theme, NowActivity activity) {
    final due = activity.dueQuestionCount;
    return NowBubble(
      key: const ValueKey('now-study'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const NowBubbleHeading(text: '学习计时与统计'),
          SizedBox(height: theme.space.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _studyStat(
                  theme,
                  '今日累计',
                  _studyDuration(activity.todayStudySeconds),
                ),
              ),
              SizedBox(width: theme.space.md),
              Expanded(
                child: _studyStat(
                  theme,
                  '本周累计',
                  _studyDuration(activity.weekStudySeconds),
                ),
              ),
            ],
          ),
          SizedBox(height: theme.space.sm),
          Row(
            children: [
              Expanded(
                child: Text(
                  due > 0 ? '今日到期 $due 道题' : '今天没有到期题目',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.text.labelLarge,
                ),
              ),
              if (due > 0)
                forui.FButton(
                  key: const ValueKey('now-review-entry'),
                  variant: forui.FButtonVariant.secondary,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => openLearning(
                    context,
                    activity.dueQuestions.first.id,
                    reviewMode: true,
                  ),
                  child: const Text('开始复习'),
                )
              else
                NowBubbleLink(label: '开始主动复习', onPressed: _startActiveReview),
            ],
          ),
          SizedBox(height: theme.space.xs),
          const _FocusEntry(),
        ],
      ),
    );
  }

  Widget _studyStat(ZhixinTheme theme, String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.text.labelMedium.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        Padding(
          padding: EdgeInsets.only(top: theme.space.xs / 2),
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.text.titleMedium.copyWith(
              fontWeight: FontWeight.w600,
              fontFeatures: theme.text.figures.fontFeatures,
            ),
          ),
        ),
      ],
    );
  }

  /// 投入时长的口语读法：不满一小时写分钟，超过写小时与剩余分钟。
  static String _studyDuration(int seconds) {
    if (seconds <= 0) return '还没有记录';
    final minutes = (seconds / 60).ceil();
    if (minutes < 60) return '$minutes 分钟';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return rest == 0 ? '$hours 小时' : '$hours 小时 $rest 分钟';
  }

  /// 首读骨架：与真卡同一种外框，引导语一根短灰条下面两行同高灰条。
  Widget _skeletonBubble(ZhixinTheme theme) {
    Widget bar({
      required double width,
      required double height,
      ShapeBorder? shape,
    }) => Container(
      width: width,
      height: height,
      decoration: ShapeDecoration(
        color: theme.colors.skeleton,
        shape:
            shape ??
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      ),
    );
    final rowShape = RoundedSuperellipseBorder(borderRadius: theme.radius.card);
    return NowBubble(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: bar(width: 72, height: 10),
          ),
          SizedBox(height: theme.space.md),
          bar(width: double.infinity, height: 44, shape: rowShape),
          SizedBox(height: theme.space.sm),
          bar(width: double.infinity, height: 44, shape: rowShape),
        ],
      ),
    );
  }

  /// 首读完成时各张卡依次淡入并上移 8 像素，相邻两张错开 40 毫秒。
  Widget _revealChild(int index, Widget child) {
    if (!_revealPlayed || _reveal.value >= 1 || context.reduceMotion) {
      return child;
    }
    return _NowRevealItem(animation: _reveal, index: index, child: child);
  }

  Widget _activityBubble(ZhixinTheme theme, PlanItem item) {
    final canOpen =
        item.questionId != null ||
        item.conversationId != null ||
        item.materialId != null;
    final label = [
      '待开始',
      if (item.dueAt != null) '截止 ${dateText(item.dueAt)}',
      if (item.estimatedMinutes != null) '约 ${item.estimatedMinutes} 分钟',
    ].join(' · ');
    return NowBubble(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NowBubbleHeading(
            text: '接下来',
            action: NowBubbleLink(label: '查看安排', onPressed: widget.onOpenPlan),
          ),
          SizedBox(height: theme.space.sm),
          NowPendingTile(
            key: const ValueKey('now-activity-island'),
            label: label,
            title: item.title,
            note: item.note.trim().isEmpty ? null : item.note,
            canOpen: canOpen,
            onPrimary: () => _openActivity(item),
            onDetail: () => _openPlanItem(item),
          ),
        ],
      ),
    );
  }

  /// 气泡卡 B：上次停在这几处。最多四条的由 continue_service 管，界面不另截。
  Widget _continueBubble(ZhixinTheme theme, List<ContinueEntry> entries) {
    return NowBubble(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NowBubbleHeading(
            text: '上次停在这几处',
            action: NowBubbleLink(
              label: '查看记录',
              onPressed: widget.onOpenRecords,
            ),
          ),
          SizedBox(height: theme.space.sm),
          NowSuggestionGroup(
            children: [
              for (final entry in entries) _continueTile(theme, entry),
            ],
          ),
        ],
      ),
    );
  }

  /// 气泡卡 C：起步建议。始终出现；空库时它紧跟问候，是首屏的主体。
  Widget _startBubble(ZhixinTheme theme) {
    return NowBubble(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const NowBubbleHeading(text: '也可以从一件小事开始'),
          SizedBox(height: theme.space.sm),
          NowSuggestionGroup(
            children: [
              NowSuggestionTile(
                icon: FLucideIcons.camera,
                title: '拍一道题问我',
                description: '框出题目，带着它开一条讨论',
                onPressed: () =>
                    _newDiscussion(imageSource: ImageSource.camera),
              ),
              NowSuggestionTile(
                icon: FLucideIcons.bookOpen,
                title: '从材料开始学习',
                description: '讲义、课件，按页读给你听',
                onPressed: widget.onOpenMaterials,
              ),
              NowSuggestionTile(
                icon: FLucideIcons.calendarClock,
                title: '查看学习安排',
                description: '待办事项、学习目标与截止时间一目了然',
                onPressed: widget.onOpenPlan,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 悬浮在底栏上方的提问输入条：始终停在底部固定位置，键盘弹出时贴着键盘上沿升起。
  Widget _floatingComposer(BuildContext context, ZhixinTheme theme) {
    final media = MediaQuery.of(context);
    final safeBottom = media.viewPadding.bottom;
    // 无系统手势条时底栏贴底留白是 12（有手势条时是 6），补齐到统一 12 的间距。
    final restingExtra = safeBottom == 0 ? theme.space.tight : 0.0;
    final bottomInset = media.padding.bottom > 0
        ? media.padding.bottom + restingExtra
        : theme.space.sm;
    final extraAboveSafe = math.max(
      0.0,
      (media.viewInsets.bottom + bottomInset) -
          math.max(safeBottom, media.viewInsets.bottom),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        theme.space.page,
        0,
        theme.space.page,
        bottomInset,
      ),
      child: ValueListenableBuilder<int>(
        valueListenable: widget.activeTab,
        builder: (context, activeTab, child) => ZhixinToastClearance(
          active: activeTab == widget.tabIndex,
          ridesAboveKeyboard: true,
          includesBottomPadding: false,
          extraClearanceAboveSafe: extraAboveSafe,
          onHeightChanged: _composerClearance.report,
          child: child!,
        ),
        child: _composer(),
      ),
    );
  }

  /// 首页输入条用实色白胶囊：底色已经足够干净，不必再叠一层毛玻璃。
  Widget _composer() => ComposerFrame(
    child: ComposerBar(
      controller: _input,
      hint: '输入问题…',
      onSend: _opening ? null : _newDiscussion,
      onPickImage: _opening ? null : _pickForDiscussion,
      pickingImage: _opening,
    ),
  );

  Widget _continueTile(ZhixinTheme theme, ContinueEntry entry) {
    final question = entry.question;
    if (question != null) return _questionTile(theme, entry, question);
    return _conversationTile(theme, entry);
  }

  Widget _questionTile(
    ZhixinTheme theme,
    ContinueEntry entry,
    Question question,
  ) {
    final time = question.lastAttemptedAt ?? question.updatedAt;
    final due = question.nextReviewAt;
    final tags = <Widget>[
      const StatusTag('待复习', tone: TagTone.attention),
      StatusTag(question.mastery.label),
      for (final tag in question.tags.take(2)) StatusTag(tag.name),
    ];
    final clue = due != null
        ? '应复习于 ${shortTime(due)}'
        : '累计 ${question.reviewCount} 次复习';
    return NowContinueTile(
      heroTag: ZhixinHeroTags.continueEntry(question.id),
      icon: FLucideIcons.notebookPen,
      tone: TagTone.attention,
      title: nowEntryTitle(entry),
      tags: tags,
      time: time == null ? null : '上次做于 ${shortTime(time)}',
      clue: clue,
      resume: question.hasOpenDraft,
      onPressed: () => openLearning(context, question.id, reviewMode: true),
    );
  }

  Widget _conversationTile(ZhixinTheme theme, ContinueEntry entry) {
    final record = entry.record!;
    final time = record.lastMessageAt ?? record.updatedAt;
    final timeLabel = time == null
        ? null
        : record.messageCount == 0
        ? '创建于 ${shortTime(time)}'
        : '最后一条 ${shortTime(time)}';
    final question = _firstLine(record.lastUserMessage);
    final clue = question == null ? '还没有提问' : '上次问：$question';
    final active = record.open;
    return NowContinueTile(
      heroTag: ZhixinHeroTags.continueEntry(record.id),
      icon: record.questionCount > 0
          ? FLucideIcons.notebookPen
          : FLucideIcons.messageCircle,
      tone: active ? TagTone.accent : TagTone.muted,
      title: nowEntryTitle(entry),
      tags: [
        StatusTag(
          record.open ? '讨论' : '已结束的讨论',
          tone: record.open ? TagTone.neutral : TagTone.muted,
        ),
        if (record.questionCount > 0) StatusTag('${record.questionCount} 道题'),
        if (DiscussionActivity.isGenerating(record.id))
          const StatusTag('正在生成回答', tone: TagTone.accent),
        if (record.hasMaterial)
          StatusTag(record.materialLabel, icon: FLucideIcons.bookOpen),
      ],
      time: timeLabel,
      clue: clue,
      onPressed: () => openDiscussion(context, record.id),
    );
  }

  /// 卡片上只放第一行，避免把整段消息塞进线索。
  static String? _firstLine(String? text) {
    final line = text?.split('\n').first.trim();
    return line == null || line.isEmpty ? null : line;
  }

  Future<void> _openActivity(PlanItem item) async {
    await openPlanItem(context, item);
  }

  Future<void> _openPlanItem(PlanItem item) async {
    await openPlanDetail(context, item.id);
  }
}

/// 首页首读后的单张卡片入场：用重绘边界与合成透明度逐张错开淡入并上移 8 像素。
class _NowRevealItem extends StatefulWidget {
  const _NowRevealItem({
    required this.animation,
    required this.index,
    required this.child,
  });

  final Animation<double> animation;
  final int index;
  final Widget child;

  @override
  State<_NowRevealItem> createState() => _NowRevealItemState();
}

class _NowRevealItemState extends State<_NowRevealItem> {
  CurvedAnimation? _fade;
  CurvedAnimation? _move;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(covariant _NowRevealItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation ||
        oldWidget.index != widget.index) {
      _disposeCurves();
      _bind();
    }
  }

  void _bind() {
    const motion = ZhixinMotion();
    final start = (widget.index * 40 / 300).clamp(0.0, 0.7);
    final end = ((widget.index * 40 + 220) / 300).clamp(start + 0.1, 1.0);
    _fade = CurvedAnimation(
      parent: widget.animation,
      curve: Interval(start, end, curve: motion.enter),
    );
    _move = CurvedAnimation(
      parent: widget.animation,
      curve: Interval(start, end, curve: motion.move),
    );
  }

  void _disposeCurves() {
    _fade?.dispose();
    _move?.dispose();
    _fade = null;
    _move = null;
  }

  @override
  void dispose() {
    _disposeCurves();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _move!,
      child: FadeTransition(
        opacity: _fade!,
        child: RepaintBoundary(child: widget.child),
      ),
      builder: (context, child) => Transform.translate(
        offset: Offset(0, 8 * (1 - _move!.value)),
        child: child,
      ),
    );
  }
}

/// 首页的专注入口：没在计时时一键打开面板，计时中显示读数与“查看”。
class _FocusEntry extends StatefulWidget {
  const _FocusEntry();

  @override
  State<_FocusEntry> createState() => _FocusEntryState();
}

class _FocusEntryState extends State<_FocusEntry> {
  FocusTimer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = AppScope.of(context).study.focus;
    if (identical(next, _timer)) return;
    _timer?.removeListener(_onTick);
    _timer = next..addListener(_onTick);
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _timer?.removeListener(_onTick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final timer = _timer!;
    final active = timer.isActive;
    final pending = timer.needsConfirmation;
    final label = pending
        ? '专注待确认'
        : active
        ? '专注中 ${clockDuration(timer.elapsed)}'
        : '专注计时';
    return Row(
      children: [
        Icon(
          pending
              ? FLucideIcons.triangleAlert
              : active
              ? FLucideIcons.timer
              : FLucideIcons.timer,
          size: 16,
          color: active ? theme.colors.primary : theme.colors.onSurfaceVariant,
        ),
        SizedBox(width: theme.space.xs),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.text.labelLarge.copyWith(
              color: active
                  ? theme.colors.primary
                  : theme.colors.onSurfaceVariant,
              fontFeatures: theme.text.figures.fontFeatures,
            ),
          ),
        ),
        forui.FButton(
          key: const ValueKey('now-focus-entry'),
          variant: forui.FButtonVariant.ghost,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          onPress: () => showFocusTimerSheet(context),
          prefix: Icon(
            active ? FLucideIcons.timer : FLucideIcons.play,
            size: 16,
          ),
          child: Text(active || pending ? '查看' : '开始专注'),
        ),
      ],
    );
  }
}

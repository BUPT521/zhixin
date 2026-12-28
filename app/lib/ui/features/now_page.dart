import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/continue_service.dart';
import '../../application/todo_merge.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/study.dart';
import '../design/keyboard_inset.dart';
import '../design/zhixin_composer.dart' show requestComposerKeyboard;
import '../design/theme.dart';
import '../design/zhixin_header.dart' show PageWidthScope;
import '../design/zhixin_toast.dart';
import '../shared/copy.dart';
import '../shared/failure_feedback.dart';
import '../shared/live_view.dart';
import '../shared/tab_aware_state.dart';
import '../shared/workspace_widgets.dart';
import 'attachment_entry.dart';
import 'capture_entry.dart';
import 'completed_todos.dart';
import 'discussion_draft.dart';
import 'navigation.dart';
import 'now_greeting.dart';
import 'now_widgets.dart';
import 'plan_actions.dart';
import 'selected_sources.dart';

/// 对话首屏保留随时可用的输入条，空库时提供三种起步动作。
/// 个人待办和复习建议共用 [mergeTodoRows] 的关联规则，分组展示。
/// 最近讨论只列自由讨论，保留用户上次写下的原话。

class NowPage extends StatefulWidget {
  const NowPage({
    super.key,
    this.inputFocus,
    required this.activeTab,
    this.tabIndex = 0,
    required this.onOpenLearning,
    required this.onOpenFreshAttempt,
    required this.onOpenDiscussion,
    required this.onOpenRecords,
    required this.onOpenMaterials,
    required this.onOpenDiscussions,
    this.onFirstRead,
  });

  /// 底栏当前栏的下标；页面自己监听，父级切栏时不再重建这一栏。
  final ValueListenable<int> activeTab;
  final int tabIndex;
  final FocusNode? inputFocus;
  final Future<void> Function(String questionId) onOpenLearning;
  final Future<void> Function(String questionId) onOpenFreshAttempt;
  final Future<void> Function(String conversationId) onOpenDiscussion;

  /// 学习库的题目页签。
  final VoidCallback onOpenRecords;

  /// 学习库的材料页签。
  final VoidCallback onOpenMaterials;

  /// 学习库的讨论页签。
  final VoidCallback onOpenDiscussions;

  /// 首屏首读完成之后调用一次；底栏用它尽早放行其余栏目的预读。
  final VoidCallback? onFirstRead;

  @override
  State<NowPage> createState() => _NowPageState();
}

class _NowPageState extends State<NowPage>
    with
        TabAwareState<NowPage>,
        FailureReporting<NowPage>,
        WidgetsBindingObserver {
  Timer? _reviewClock;
  final _draft = QuestionEntryDraft();
  NewQuestionDraft? get _pending => _draft.selected;
  late final _inputFocus = widget.inputFocus ?? FocusNode();
  final _scroll = ScrollController();
  bool _opening = false;
  bool _showAllReviews = false;

  /// 首屏摘要的订阅：最近讨论、待办与空库判断一次读回（ADR-0014）。
  ///
  /// 切到这一栏时才建立，之后常驻；跳去学习、讨论再回来不再手动重读。
  Stream<NowHome>? _stream;

  /// 还没有读到内容时读取失败：内容区留下说明与重试，不留一个空白的骨架。
  String? _loadFailure;

  /// 定时或回到前台时换流，刷新失败仍保留上一次的首页。
  NowHome? _lastHome;

  /// 账号快照是否已登录；还没读到时为空，不显示未登录说明。
  bool? _signedIn;

  /// 待办写入动作：每次用到时按当前上下文新建一份。
  TodoActions get _todo => TodoActions(context: context);

  @override
  ValueListenable<int>? get tabActiveListenable => widget.activeTab;

  @override
  int get tabIndex => widget.tabIndex;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reviewClock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted &&
          isTabActive &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _retry();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = AppScope.of(context);
    _draft.bindSpace(scope.dataVersion);
    // 未显示的页面不提前订阅，也不在后台读；切到对话时再开始。
    if (_stream == null && isTabActive) _stream = _createStream();
    if (_signedIn == null && scope.dataReady) _loadAccountState();
  }

  @override
  void dispose() {
    _reviewClock?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _draft.dispose();
    if (widget.inputFocus == null) _inputFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 回到前台时重算一次问候：跨过时段之后句子跟着换。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && isTabActive) _retry();
  }

  Stream<NowHome> _createStream() =>
      AppScope.of(context).study.continueLast.watchHome(
        // 切到别的页签之后这一栏不再为写入反复读库，切回来补读一次。
        visible: tabVisibilityOf(context),
      );

  /// 换一条新流：读取失败之后就地点重试走这里，写入之后的重读由数据层完成。
  void _retry() {
    setState(() {
      _loadFailure = null;
      _stream = _createStream();
    });
  }

  /// 新结果回来了：清掉上一次失败留下的说明，首读通知一次。
  void _onHome(NowHome home) {
    final firstRead = _lastHome == null;
    _lastHome = home;
    if (_loadFailure != null) setState(() => _loadFailure = null);
    if (firstRead) widget.onFirstRead?.call();
  }

  void _onHomeError(Object error, StackTrace stack) {
    if (_lastHome != null) {
      if (!mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '更新待办和最近讨论',
        kind: 'now_read',
        next: '稍后会自动重试',
      );
      return;
    }
    reportFailure(
      error,
      stack,
      action: '读取待办和最近讨论',
      kind: 'now_read',
      next: retryInline,
      show: (message) => _loadFailure = message,
    );
  }

  /// 切到这一栏时接着订阅；已经有的订阅常驻，切回来不重新读。
  @override
  void onTabBecameActive() {
    setState(() => _stream ??= _createStream());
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

  /// 离开提问去查找或处理记录时保留草稿和选区。返回后只在明确选择提问时聚焦。
  void _leaveComposer(Future<void> Function() open) {
    _inputFocus.unfocus();
    unawaited(open());
  }

  Future<void> _openSearch() => openSearchPage(
    context,
    onStartQuestion: _focusComposer,
    onOpenLearning: widget.onOpenLearning,
    onOpenFreshAttempt: widget.onOpenFreshAttempt,
    onOpenDiscussion: widget.onOpenDiscussion,
  );

  /// 输入条左边加号：先选图片或文件，再带着输入框里的文字进入新讨论。
  ///
  /// 取消就留在首屏，输入框里的文字原样保留。
  Future<void> _pickForDiscussion() async {
    if (_opening) return;
    final version = _draft.spaceVersion;
    final choice = await chooseAttachment(context);
    if (choice == null || !mounted || _draft.spaceVersion != version) return;
    switch (choice) {
      case PhotoAttachment(:final source):
        await _newDiscussion(imageSource: source);
      case DocumentAttachment():
        await _newDiscussion(pickDocument: true);
    }
  }

  /// 取图或导入期间如果切换了空间，就不再带入刚才的文件。
  Future<void> _newDiscussion({
    ImageSource? imageSource,
    bool pickDocument = false,
  }) async {
    if (_opening) return;
    setState(() => _opening = true);
    final version = _draft.spaceVersion;
    bool sameSpace() => mounted && _draft.spaceVersion == version;
    try {
      final photos = <XFile>[];
      String? imported;
      if (imageSource != null) {
        final picked = await pickCaptureWithinLimit(
          context,
          imageSource,
          current: _pending?.images.length ?? 0,
        );
        if (picked == null || !sameSpace()) return;
        photos.add(picked);
      } else if (pickDocument) {
        imported = await importDocumentAttachment(context);
        if (imported == null || !sameSpace()) return;
      }
      if (!mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      await openNewDiscussion(
        context,
        initialDocumentId: imported,
        initialImages: photos,
        autoSend: imported == null && photos.isEmpty,
        draft: _draft,
      );
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  /// 带有未发出的图片、文件或上下文时，先回到讨论核对，不能从首页代发。
  void _sendFromComposer() {
    if (_opening) return;
    if (_draft.input.text.trim().isEmpty && _pending == null) {
      requestComposerKeyboard(_inputFocus);
      return;
    }
    unawaited(_newDiscussion());
  }

  /// 提问入口只聚焦输入条，保留首屏正在编辑的文字。
  void _focusComposer() {
    requestComposerKeyboard(_inputFocus);
  }

  /// 输入条相机入口：直接拍题并带当前草稿进入新讨论。
  void _openCamera() {
    unawaited(_newDiscussion(imageSource: ImageSource.camera));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final shortBody = TabScaffold.hasShortBody(context);
    final compact =
        shortBody || MediaQuery.textScalerOf(context).scale(14) > 18;
    final content = LiveView<NowHome>(
      stream: _stream,
      onData: _onHome,
      onError: _onHomeError,
      builder: (context, home, _) =>
          _homeBody(context, theme, home ?? _lastHome),
    );
    final composer = _floatingComposer(
      maxLines: shortBody
          ? 1
          : compact
          ? 2
          : 5,
    );
    final header = DialogueHeader(onSearch: () => _leaveComposer(_openSearch));
    Widget buildPage(Widget? currentHeader) => ColoredBox(
      color: theme.colors.surface,
      // 平板横屏按两栏排，放宽到 [dashboardMaxWidth]，不在 720 里挤两栏、
      // 两边各空出两百多点。
      child: PageWidthScope(
        maxWidth: dashboardMaxWidth,
        child: TabScaffold(
          primaryScrollController: _scroll,
          header: currentHeader,
          child: PageWidth(
            // 顶栏与输入区都在滚动视口外，待办与讨论滚动时不会穿过固定控件。
            child: SafeArea(
              bottom: false,
              child: Column(
                children: [
                  Expanded(child: content),
                  composer,
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // 常规竖屏与平板下顶栏不会随键盘高度显隐，跳过 LayoutBuilder，避免键盘
    // 起落的每一帧都重建整页骨架、玻璃搜索胶囊与滚动容器。
    if (!compact) return buildPage(header);
    return LayoutBuilder(
      builder: (context, constraints) {
        // 横屏键盘弹起后可能只剩一行输入区，优先保留编辑和发送操作。
        final hideHeader =
            constraints.maxHeight < MediaQuery.sizeOf(context).height &&
            constraints.maxHeight - MediaQuery.paddingOf(context).vertical <
                150;
        return buildPage(hideHeader ? null : header);
      },
    );
  }

  /// 一屏内容：问候、新对话引导（或空库起步动作）、待办与最近讨论。
  Widget _homeBody(BuildContext context, ZhixinTheme theme, NowHome? home) {
    final now = AppScope.of(context).clock();
    final greeting = Text(
      nowGreeting(home, now),
      key: const ValueKey('now-greeting'),
      style: theme.text.bodyLarge.copyWith(
        height: 1.5,
        color: theme.colors.onSurfaceVariant,
      ),
    );
    final guide = home == null || home.libraryEmpty
        ? null
        : NowDialogueGuide(
            onAsk: _focusComposer,
            onCamera: _openCamera,
            onImport: widget.onOpenMaterials,
            busy: _opening,
          );
    final body = <Widget>[
      if (home == null && _loadFailure == null)
        const NowSkeleton()
      else if (home == null)
        InlineNotice(
          key: const ValueKey('now-load-failure'),
          message: _loadFailure!,
          onRetry: _retry,
          margin: EdgeInsets.zero,
        )
      else if (!home.libraryEmpty)
        _todoAndRecent(theme, home, now),
    ];
    final padding = EdgeInsets.fromLTRB(
      nowPageInset,
      4,
      nowPageInset,
      nowShortLandscape(context) ? 4 : 12,
    );
    final scaler = MediaQuery.textScalerOf(context);
    final greetingHeight = scaler.scale(theme.text.bodyLarge.fontSize!) * 1.5;
    final shortScreen = MediaQuery.sizeOf(context).height < 480;
    return CustomScrollView(
      key: const PageStorageKey('now-scroll'),
      controller: _scroll,
      dragStartBehavior: pageDragStartBehavior,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverPadding(
          padding: padding,
          sliver: SliverLayoutBuilder(
            builder: (context, constraints) {
              final height =
                  constraints.viewportMainAxisExtent - padding.vertical;
              if (home?.libraryEmpty == true) {
                return SliverToBoxAdapter(
                  child: _starterSection(
                    context,
                    theme,
                    greeting,
                    constraints.crossAxisExtent,
                    height,
                  ),
                );
              }
              // 首条待办出现后优先给记录留出空间，键盘上方放不下问候和
              // 三个入口时只保留入口。待办列表不随视口高度重新构建。
              final tight = guide != null && height < 260;
              final showGreeting =
                  guide == null || height >= greetingHeight + 8 + 80;
              return SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showGreeting) ...[
                      greeting,
                      SizedBox(height: shortScreen || tight ? 8 : 16),
                    ],
                    if (guide != null) ...[
                      guide,
                      SizedBox(height: tight ? 8 : 22),
                    ],
                    ...body,
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 待办与最近讨论：宽屏左待办、右最近讨论，窄屏一列；最近讨论为空时整节隐藏。
  Widget _todoAndRecent(ZhixinTheme theme, NowHome home, DateTime now) {
    final discussions = home.recentDiscussions.take(3).toList(growable: false);
    final recent = discussions.isEmpty
        ? null
        : _recentSection(theme, discussions, now);
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final rows = home.activity.todoRows;
    final tasks = rows.where((row) => row.persistent).toList();
    final suggestions = rows.where((row) => row.temporaryDue).toList();
    return NowColumns(
      hasTasks: tasks.isNotEmpty,
      todo: _todoSection(tasks, now, hasCompleted: home.hasCompletedItems),
      recent: recent,
      reviews: suggestions.isEmpty ? null : _reviewSection(suggestions, now),
      shortLandscape: landscape && TabScaffold.hasShortBody(context),
    );
  }

  Widget _todoSection(
    List<TodoRow> tasks,
    DateTime now, {
    required bool hasCompleted,
  }) {
    final actions = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (hasCompleted)
          NowTextLink(
            key: const ValueKey('now-todo-completed'),
            label: tasks.isEmpty ? '已完成的待办' : '已完成',
            semanticsLabel: '查看已完成的待办',
            onPressed: () => _leaveComposer(() => showCompletedTodos(context)),
          ),
        NowTextLink(
          key: const ValueKey('now-todo-add'),
          label: tasks.isEmpty ? '添加待办' : '添加',
          semanticsLabel: '添加待办',
          onPressed: () => _leaveComposer(() => TodoActions.add(context)),
        ),
      ],
    );
    return Column(
      key: const ValueKey('now-todo-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tasks.isNotEmpty) ...[
          NowSectionHeader(title: todoName, action: actions),
          for (final (index, task) in tasks.indexed) ...[
            if (index > 0) const HairlineDivider(),
            _todoRow(task, now),
          ],
        ] else
          Align(alignment: AlignmentDirectional.centerEnd, child: actions),
      ],
    );
  }

  Widget _reviewSection(List<TodoRow> suggestions, DateTime now) {
    const preview = 3;
    final visible = _showAllReviews ? suggestions : suggestions.take(preview);
    return Column(
      key: const ValueKey('now-review-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const NowSectionHeader(title: '复习建议'),
        for (final (index, suggestion) in visible.indexed) ...[
          if (index > 0) const HairlineDivider(),
          _todoRow(suggestion, now),
        ],
        if (suggestions.length > preview)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: NowTextLink(
              key: const ValueKey('now-toggle-reviews'),
              label: _showAllReviews
                  ? '收起'
                  : '查看其余 ${suggestions.length - preview} 道',
              semanticsLabel: _showAllReviews ? '收起复习建议' : '展开全部复习建议',
              onPressed: () =>
                  setState(() => _showAllReviews = !_showAllReviews),
            ),
          ),
      ],
    );
  }

  Widget _todoRow(TodoRow row, DateTime now) {
    final item = row.item;
    final startLabel = todoStartLabel(row.startAt, now);
    final checkable = item != null && item.open;
    return NowTodoRow(
      key: ValueKey('now-todo-${item?.id ?? 'due-${row.question?.id}'}'),
      suggestion: row.temporaryDue,
      completeKey: !checkable ? null : ValueKey('now-todo-complete-${item.id}'),
      completeLabel: checkable ? '完成「${item.title}」' : null,
      title: row.title,
      meta: [
        if (startLabel.isNotEmpty) startLabel,
        if (item != null) ?todoLinkLabel(item),
        if (row.temporaryDue && row.dueAt != null)
          dueReviewLabel(row.dueAt!, now),
      ],
      onComplete: checkable ? () => unawaited(_completeTodo(item)) : null,
      onLongPress: item == null
          ? null
          : () => _leaveComposer(() => _openTodoSheet(item)),
      showMore: item != null && item.targets.isNotEmpty,
      onPressed: () => _leaveComposer(() => _openTodoRow(row)),
    );
  }

  /// 有关联内容的待办先看原文，无关联内容的待办就地操作。
  Future<void> _openTodoRow(TodoRow row) async {
    final item = row.item;
    if (item != null) {
      if (item.targets.isNotEmpty) {
        await openPlanItem(context, item);
      } else {
        await _openTodoSheet(item);
      }
    } else if (row.questionId case final id?) {
      await openLearning(context, id);
    }
  }

  /// 长按人工待办：就地编辑、完成或删除。
  Future<void> _openTodoSheet(PlanItem item) => _todo.openSheet(item);

  /// 勾选完成一条人工待办；到期题临时行没有这一条路径。
  Future<void> _completeTodo(PlanItem item) => _todo.complete(item);

  /// 最近讨论：最多三行，无数据时整节不出现。
  Widget _recentSection(
    ZhixinTheme theme,
    List<ConversationRecord> records,
    DateTime now,
  ) {
    return Column(
      key: const ValueKey('now-recent-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NowSectionHeader(
          title: '最近讨论',
          action: NowTextLink(
            key: const ValueKey('now-recent-all'),
            label: '全部',
            semanticsLabel: '查看全部讨论',
            onPressed: widget.onOpenDiscussions,
          ),
        ),
        const SizedBox(height: 2),
        for (var index = 0; index < records.length; index++) ...[
          if (index > 0) const HairlineDivider(),
          _discussionRow(theme, records[index], now),
        ],
      ],
    );
  }

  Widget _discussionRow(
    ZhixinTheme theme,
    ConversationRecord record,
    DateTime now,
  ) {
    final time = record.lastMessageAt ?? record.updatedAt;
    return NowDiscussionRow(
      key: ValueKey('now-recent-${record.id}'),
      title: nowDiscussionTitle(record),
      excerpt: nowDiscussionExcerpt(record),
      meta: [
        if (record.questionCount > 0) '${record.questionCount} 道题',
        if (time != null) nowRelativeTime(time, now),
      ],
      onPressed: () => _leaveComposer(() => openDiscussion(context, record.id)),
    );
  }

  /// 按顶栏与输入区之间的实际余高排三项。键盘上方放不下三行时才并排。
  Widget _starterSection(
    BuildContext context,
    ZhixinTheme theme,
    Widget greeting,
    double width,
    double height,
  ) {
    final scaler = MediaQuery.textScalerOf(context);
    final title = theme.text.rowTitle;
    const askTitle = '直接问一个问题';
    final unit = scaler.scale(title.fontSize!);
    final line = (unit * title.height!).ceilToDouble();
    final greetingHeight = scaler.scale(theme.text.bodyLarge.fontSize!) * 1.5;
    final heading = theme.text.sectionTitle;
    final headingHeight = scaler.scale(heading.fontSize!) * heading.height!;
    // 预留图标、标题间距与两侧内边距。三行能排下时，先收起副标题，再收起问候。
    final askWidth = unit * askTitle.length;
    final compact =
        width < askWidth + 40 + 14 + 32 ||
        height <
            greetingHeight +
                headingHeight +
                44 +
                3 * (math.max(40.0, line) + 24);
    final stackHeight = 16 + 3 * (math.max(32.0, line) + 12);
    final inline = width < askWidth + 32 + 10 + 24 || height < stackHeight;
    final showGreeting =
        !compact || height >= greetingHeight + 8 + (inline ? 80 : stackHeight);
    final tiles = [
      NowStarterTile(
        key: const ValueKey('now-start-photo'),
        icon: FLucideIcons.camera,
        title: '拍一道题',
        compact: compact,
        shortLabel: inline ? '拍题' : null,
        onPressed: _opening ? null : _openCamera,
      ),
      NowStarterTile(
        key: const ValueKey('now-start-import'),
        icon: FLucideIcons.fileText,
        title: '导入材料',
        compact: compact,
        shortLabel: inline ? '导入' : null,
        onPressed: widget.onOpenMaterials,
      ),
      NowStarterTile(
        key: const ValueKey('now-start-ask'),
        icon: FLucideIcons.messageCircle,
        title: askTitle,
        compact: compact,
        shortLabel: inline ? '提问' : null,
        onPressed: _focusComposer,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showGreeting) ...[greeting, SizedBox(height: compact ? 8 : 16)],
        if (!compact) ...[
          const NowSectionHeader(title: '想从哪里开始？'),
          const SizedBox(height: 8),
        ],
        if (inline)
          Row(
            spacing: 8,
            children: [for (final tile in tiles) Expanded(child: tile)],
          )
        else
          Column(
            spacing: compact ? 8 : 10,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: tiles,
          ),
      ],
    );
  }

  /// 输入条在底栏和键盘上方之间随系统键盘移动。
  Widget _floatingComposer({required int maxLines}) {
    final sources = AppScope.of(context).broughtSources;
    return _KeyboardRidingComposer(
      activeTab: widget.activeTab,
      tabIndex: widget.tabIndex,
      note: _signedIn == false
          ? Center(
              key: const ValueKey('now-signed-out-note'),
              widthFactor: 1,
              heightFactor: 1,
              child: NowTextLink(
                label: '登录与知新对话',
                semanticsLabel: '登录与知新对话',
                centered: true,
                onPressed: _opening
                    ? null
                    : () async {
                        _inputFocus.unfocus();
                        await openAccount(context);
                        if (mounted) _loadAccountState();
                      },
              ),
            )
          : null,
      child: ListenableBuilder(
        listenable: Listenable.merge([sources, _draft]),
        builder: (context, _) => NowComposerBar(
          maxLines: maxLines,
          controller: _draft.input,
          focusNode: _inputFocus,
          busy: _opening,
          onSend: _sendFromComposer,
          onAdd: _pickForDiscussion,
          onCamera: _openCamera,
          selected: _pending,
          onClearSelections: _draft.clearSelections,
          sourceReview: sources.isEmpty
              ? null
              : SelectedSourcesLabel(
                  _pending == null
                      ? '下次回答 · ${sources.length} 条来源'
                      : '${sources.length} 条来源',
                  key: const ValueKey('now-review-sources'),
                  onReview: _opening
                      ? null
                      : () => reviewSelectedSources(context),
                  compactCount: sources.length,
                ),
        ),
      ),
    );
  }
}

/// 输入条在停靠位与“贴合键盘上沿”之间过渡的半宽，避免速度突变。
const double _keyboardBlendRadius = 64.0;

/// 计算输入条底边离屏幕底边的目标距离。
///
/// 在停靠位与 `keyboardHeight + gap` 的交界附近以二阶连续曲线衔接，让位移速度与
/// 加速度都在两端平滑归零：升起时温和起步，回落时先减速再落稳在停靠位；两端之外
/// 精确停在 [restingBottom] 或 `keyboardHeight + gap`，任何时候都不低于停靠位，
/// 也不侵入键盘上方的最小间距。系统开启“减少动态效果”时退回直接分段取大值。
@visibleForTesting
double smoothComposerBottom({
  required double keyboardHeight,
  required double restingBottom,
  required double gap,
  bool reduceMotion = false,
}) {
  final hard = math.max(restingBottom, keyboardHeight + gap);
  if (reduceMotion) return hard;
  final blend = math.min(restingBottom - gap, _keyboardBlendRadius);
  if (blend <= 0) return hard;
  final offset = (keyboardHeight + gap) - restingBottom;
  if (offset <= -blend) return restingBottom;
  if (offset >= blend) return keyboardHeight + gap;
  final t = (offset + blend) / (2 * blend);
  return restingBottom + blend * t * t * t * (2 - t);
}

/// 用同一帧键盘位置计算底部留白和提示位置，收起时不再额外播放动画。
class _KeyboardRidingComposer extends StatelessWidget {
  const _KeyboardRidingComposer({
    required this.activeTab,
    required this.tabIndex,
    required this.note,
    required this.child,
  });

  final ValueListenable<int> activeTab;
  final int tabIndex;
  final Widget? note;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = KeyboardInsetScope.maybeOf(context);
    final keyboard = scope?.height ?? MediaQuery.viewInsetsOf(context).bottom;
    final bottom = smoothComposerBottom(
      keyboardHeight: keyboard,
      restingBottom:
          scope?.restingBottom ?? MediaQuery.paddingOf(context).bottom,
      gap: context.zhixin.space.sm,
      reduceMotion: context.reduceMotion,
    );
    final viewPadding = MediaQuery.viewPaddingOf(context).bottom;
    final showingNote = keyboard == 0 && note != null;
    // 提示只在停靠位显示，并固定占用首槽：输入框始终留在第二槽，说明显隐时
    // 不卸载输入条子树，避免焦点与输入法连接中断。
    final stableContent = LayoutBuilder(
      builder: (context, bounds) {
        // 矮横屏按扣过安全区和页边距的实际宽度排。说明含七个字，输入条要
        // 留下添加、语音、拍题三个按钮、边距及至少两个全角字的位置。
        final theme = context.zhixin;
        final scaler = MediaQuery.textScalerOf(context);
        final noteWidth = 7 * scaler.scale(theme.text.caption.fontSize!) + 16;
        final inputWidth =
            3 * 44 + 24 + 2 * scaler.scale(theme.text.control.fontSize!);
        final inline =
            showingNote &&
            nowShortLandscape(context) &&
            bounds.maxWidth >= noteWidth + theme.space.md + inputWidth;
        return Flex(
          direction: inline ? Axis.horizontal : Axis.vertical,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: inline
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.stretch,
          spacing: inline ? theme.space.md : 0,
          children: [
            showingNote ? note! : const SizedBox.shrink(),
            Expanded(flex: inline ? 1 : 0, child: child),
          ],
        );
      },
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        nowPageInset,
        showingNote || nowShortLandscape(context) ? 0 : 8,
        nowPageInset,
        math.max(0.0, bottom - keyboard),
      ),
      child: ValueListenableBuilder<int>(
        valueListenable: activeTab,
        child: RepaintBoundary(child: stableContent),
        builder: (context, current, boundary) => ZhixinToastClearance(
          active: current == tabIndex,
          ridesAboveKeyboard: true,
          includesBottomPadding: false,
          extraClearanceAboveSafe: math.max(
            0.0,
            bottom - math.max(viewPadding, keyboard),
          ),
          child: boundary!,
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import 'package:image_picker/image_picker.dart';

import '../app_scope.dart';
import '../application/context_service.dart';
import '../application/continue_service.dart';
import '../domain/models/conversation.dart';
import '../domain/models/study.dart';
import '../domain/models/study_plan.dart';
import 'attachment_entry.dart';
import 'capture_entry.dart';
import 'discussion_activity.dart';
import 'failure_feedback.dart';
import 'format.dart';
import 'live_view.dart';
import 'navigation.dart';
import 'tab_aware_state.dart';
import 'workspace_widgets.dart';
import 'zhixin_composer.dart';
import 'zhixin_header.dart';
import 'zhixin_toast.dart';

/// 新问题与继续学习各有入口，首页不再隐式续接上一条讨论。
class NowPage extends StatefulWidget {
  const NowPage({
    super.key,
    required this.activeTab,
    this.tabIndex = 0,
    required this.onOpenLearning,
    required this.onOpenPlan,
    required this.onOpenRecords,
    required this.onOpenMaterials,
    this.onFirstRead,
  });

  /// 底栏当前栏的下标；页面自己监听，父级切栏时不再重建这一栏。
  final ValueListenable<int> activeTab;
  final int tabIndex;
  final Future<void> Function(String questionId) onOpenLearning;
  final VoidCallback onOpenPlan;
  final VoidCallback onOpenRecords;
  final VoidCallback onOpenMaterials;

  /// 首页首读完成之后调用一次；底栏用它尽早放行其余三栏的预读。
  final VoidCallback? onFirstRead;

  @override
  State<NowPage> createState() => _NowPageState();
}

class _NowPageState extends State<NowPage> with TabAwareState<NowPage> {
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

  /// 底部悬浮输入条的净高度，供滚动列表底边距同步让位。
  final ValueNotifier<double> _composerClearance = ValueNotifier<double>(56.0);

  @override
  ValueListenable<int>? get tabActiveListenable => widget.activeTab;

  @override
  int get tabIndex => widget.tabIndex;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    DiscussionActivity.generating.removeListener(_onGeneratingChanged);
    DiscussionActivity.generating.addListener(_onGeneratingChanged);
    // 未显示的页面不提前订阅，也不在后台读；切到首页时再开始。
    if (_stream == null && isTabActive) _stream = _createStream();
  }

  @override
  void dispose() {
    DiscussionActivity.generating.removeListener(_onGeneratingChanged);
    _input.dispose();
    _scroll.dispose();
    _composerClearance.dispose();
    super.dispose();
  }

  void _updateComposerClearance(double height) {
    if (!mounted) return;
    if ((height - _composerClearance.value).abs() > 0.5) {
      _composerClearance.value = height;
    }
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

  /// 新结果回来了：清掉上一次失败留下的说明。
  void _onHome(NowHome _) {
    if (_loadFailure != null) setState(() => _loadFailure = null);
    if (_firstReadReported) return;
    _firstReadReported = true;
    widget.onFirstRead?.call();
  }

  void _onHomeError(Object error, StackTrace stack) {
    if (!mounted) return;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '读取首页的学习安排',
      kind: 'now_read',
      kept: '屏幕上已经显示的内容保持不变',
      next: '可以点重试再读一次',
    );
    setState(() => _loadFailure = message);
    showToast(context, message);
  }

  /// 切到这一栏时接着订阅；已经有的订阅常驻，切回来不重新读。
  @override
  void onTabBecameActive() {
    if (_stream == null) setState(() => _stream = _createStream());
  }

  /// 生成开始或结束时重画卡片；消息数与摘要随订阅更新。
  void _onGeneratingChanged() {
    if (!mounted || !isTabActive) return;
    setState(() {});
  }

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
  Future<void> _newDiscussion({ImageSource? imageSource}) async {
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
      header: const ZhixinHeader(nested: false, title: Text('知新')),
      child: PageWidth(
        child: Stack(
          children: [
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

  /// 一屏内容：顶部展示当前活动与继续入口，输入条固定悬浮在底栏上方。
  ///
  /// 首读用与卡片同高的骨架占位，读完原位替换；读取失败时就地留下说明与
  /// 重试（ADR-0014）。
  Widget _homeBody(
    BuildContext context,
    ZhixinTheme theme,
    NowHome? home, {
    required bool loading,
  }) {
    final activity = home?.activity;
    final showActivity = !loading && activity != null && !activity.isEmpty;
    if (showActivity) _lastActivity = activity;
    final displayedActivity = showActivity ? activity : _lastActivity;
    final entries = home?.continueEntries ?? const <ContinueEntry>[];
    final sections = <WidgetBuilder>[
      // 活动清空时卡片同步平滑收起，下方“继续上次”通过 first 标志接管首节间距。
      (_) => ExpandReveal(
        visible: showActivity,
        child: displayedActivity != null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _activitySections(theme, displayedActivity),
              )
            : const SizedBox.shrink(),
      ),
      (_) => _pageInset(
        theme,
        SectionHeading(
          title: '继续上次',
          first: !showActivity,
          action: SectionLink(label: '查看记录', onPressed: widget.onOpenRecords),
        ),
      ),
    ];
    return CustomScrollView(
      key: const PageStorageKey('now-scroll'),
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        ValueListenableBuilder<double>(
          valueListenable: _composerClearance,
          builder: (context, composerHeight, child) => SliverPadding(
            // 水平留白交给各节自己加：浮岛卡片比其余内容宽出一档，整页不能
            // 再套一层统一的左右边距；底部让出底栏与悬浮输入条的高度。
            padding: theme.space
                .scrollInsets(
                  context,
                  bottom: theme.space.page + composerHeight,
                  includeBottom: true,
                )
                .copyWith(left: 0, right: 0),
            sliver: child,
          ),
          child: SliverMainAxisGroup(
            slivers: [
              SliverList.builder(
                key: const ValueKey('now-actions'),
                itemCount: sections.length,
                itemBuilder: (context, index) => sections[index](context),
              ),
              FadeIn.sliver(
                key: const ValueKey('continue-content'),
                trigger: loading,
                playOnInit: false,
                child: _continueList(theme, entries, loading: loading),
              ),
              SliverToBoxAdapter(
                child: _pageInset(
                  theme,
                  Padding(
                    padding: EdgeInsets.only(top: theme.space.md),
                    child: _shortcuts(theme),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 悬浮在底栏上方的提问输入条：始终停在底部固定位置，键盘弹出时贴着键盘上沿升起。
  Widget _floatingComposer(BuildContext context, ZhixinTheme theme) {
    final media = MediaQuery.of(context);
    final bottomInset = math.max(media.padding.bottom, theme.space.sm);
    final safeBottom = media.viewPadding.bottom;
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
          onHeightChanged: _updateComposerClearance,
          child: child!,
        ),
        child: _composer(),
      ),
    );
  }

  /// 一屏内容的常规左右留白；浮岛卡片用 [ZhixinSpace.island] 另算。
  Widget _pageInset(ZhixinTheme theme, Widget child) => Padding(
    padding: EdgeInsets.symmetric(horizontal: theme.space.page),
    child: child,
  );

  Widget _continueList(
    ZhixinTheme theme,
    List<ContinueEntry> entries, {
    required bool loading,
  }) {
    final failure = _loadFailure;
    // 首读失败：说明与重试占用继续入口的位置，输入区照常可用。
    if (failure != null && loading) {
      return SliverToBoxAdapter(
        child: _pageInset(
          theme,
          InlineNotice(message: failure, onRetry: _retry),
        ),
      );
    }
    if (!loading && entries.isEmpty) {
      return SliverToBoxAdapter(
        child: _pageInset(
          theme,
          const EmptyCard(
            icon: FLucideIcons.bookmark,
            title: '随时回来继续学习',
            description: '开始提问后，讨论和材料位置会保存在这里。',
          ),
        ),
      );
    }
    if (loading) {
      return SliverToBoxAdapter(
        child: _pageInset(theme, const ListSkeleton(rows: 2, rowHeight: 76)),
      );
    }
    // 继续入口是同一类行：共用一张卡片，行间由卡片画发丝分隔线，不再每张
    // 各套一层卡片与间距。
    return SliverToBoxAdapter(
      child: _pageInset(
        theme,
        // 首读时这里是与行同高的骨架，读完换成“继续上次”的卡片：卡片淡入，
        // 灰条不会在同一帧里直接变成文字。
        FadeIn(
          rise: false,
          child: GroupCard(
            dividerIndent: theme.space.lg + theme.space.md + 36,
            children: [
              for (final entry in entries) _continueCard(theme, entry),
            ],
          ),
        ),
      ),
    );
  }

  /// 输入区与讨论页共用同一条液态玻璃输入胶囊：外框与按钮位置不再各写一份。
  Widget _composer() => ComposerFrame(
    glass: true,
    child: ComposerBar(
      controller: _input,
      hint: '输入问题…',
      onSend: _opening ? null : _newDiscussion,
      onPickImage: _opening ? null : _pickForDiscussion,
      pickingImage: _opening,
    ),
  );

  /// 次级入口：材料与系统学习排在输入区下面，用轻量的文字按钮，不与主输入区和“继续上次”抢重心。
  Widget _shortcuts(ZhixinTheme theme) {
    return Wrap(
      spacing: theme.space.sm,
      runSpacing: theme.space.xs,
      children: [
        forui.FButton(
          variant: forui.FButtonVariant.ghost,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          prefix: const Icon(FLucideIcons.bookOpen),
          onPress: widget.onOpenMaterials,
          child: const Text('从材料开始学习'),
        ),
        forui.FButton(
          variant: forui.FButtonVariant.ghost,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          prefix: const Icon(FLucideIcons.route),
          onPress: () => openStudyPlanList(
            context,
            onOpenMaterials: widget.onOpenMaterials,
          ),
          child: const Text('系统学习'),
        ),
      ],
    );
  }

  Widget _continueCard(ZhixinTheme theme, ContinueEntry entry) {
    final plan = entry.plan;
    if (plan != null) return _planCard(theme, plan);
    return _conversationCard(theme, entry.record!);
  }

  Widget _planCard(ZhixinTheme theme, StudyPlan plan) {
    final updatedAt = plan.updatedAt;
    final next = plan.nextStepTitle?.trim();
    final clue = next == null || next.isEmpty ? '没有待完成的步骤' : '下一步：$next';
    return _ContinueRow(
      heroTag: ZhixinHeroTags.continueEntry(plan.id),
      leading: const LeadingIcon(FLucideIcons.route),
      title: plan.title,
      tags: [
        const StatusTag('系统学习', tone: TagTone.accent),
        StatusTag(plan.progressLabel),
      ],
      time: updatedAt == null ? null : '上次推进 ${shortTime(updatedAt)}',
      clue: clue,
      onPress: () async {
        await openStudyPlan(context, plan.id);
      },
    );
  }

  Widget _conversationCard(ZhixinTheme theme, ConversationRecord record) {
    final hasDraft = record.hasDraft;
    final time = hasDraft
        ? (record.draftUpdatedAt ?? record.updatedAt)
        : (record.updatedAt ?? record.lastMessageAt);
    final timeLabel = time == null
        ? null
        : hasDraft
        ? '上次写于 ${shortTime(time)}'
        : record.messageCount == 0
        ? '创建于 ${shortTime(time)}'
        : '最后一条 ${shortTime(time)}';
    final question = _firstLine(record.lastUserMessage);
    final clue = hasDraft
        ? record.draftSnippet == null
              ? '还没有写下内容，打开接着写'
              : '写到了：${record.draftSnippet}'
        : question == null
        ? '还没有提问'
        : '上次问：$question';
    final active = hasDraft || record.open;
    return _ContinueRow(
      heroTag: ZhixinHeroTags.continueEntry(record.id),
      leading: LeadingIcon(
        hasDraft ? FLucideIcons.notebookPen : FLucideIcons.messageCircle,
        tone: hasDraft
            ? TagTone.attention
            : active
            ? TagTone.accent
            : TagTone.muted,
      ),
      title: _recordTitle(record),
      tags: [
        if (hasDraft)
          const StatusTag('未提交草稿', tone: TagTone.attention)
        else
          StatusTag(
            record.open ? '讨论' : '已结束的讨论',
            tone: record.open ? TagTone.neutral : TagTone.muted,
          ),
        if (DiscussionActivity.isGenerating(record.id))
          const StatusTag('正在生成回答', tone: TagTone.accent),
        if (record.hasMaterial)
          StatusTag(record.materialLabel, icon: FLucideIcons.bookOpen),
      ],
      time: timeLabel,
      clue: clue,
      resume: hasDraft,
      onPress: () async {
        if (hasDraft) {
          await widget.onOpenLearning(record.id);
        } else {
          await openDiscussion(context, record.id);
        }
      },
    );
  }

  /// 有标题时用标题；没有标题时用最近一次提问的第一行，其次用记录类型。
  static String _recordTitle(ConversationRecord record) {
    final title = record.title?.trim();
    if (title != null && title.isNotEmpty) return title;
    return _firstLine(record.lastUserMessage) ?? record.displayTitle;
  }

  /// 卡片上只放第一行，避免把整段消息塞进标题或线索。
  static String? _firstLine(String? text) {
    final line = text?.split('\n').first.trim();
    return line == null || line.isEmpty ? null : line;
  }

  List<Widget> _activitySections(ZhixinTheme theme, NowActivity activity) {
    final pending = activity.pending;
    if (pending == null) return const [];
    return [
      _pageInset(
        theme,
        SectionHeading(
          title: '接下来',
          first: true,
          action: SectionLink(label: '查看安排', onPressed: widget.onOpenPlan),
        ),
      ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: theme.space.island),
        child: _pendingActivityCard(theme, pending, feature: true),
      ),
    ];
  }

  Widget _pendingActivityCard(
    ZhixinTheme theme,
    PlanItem item, {
    required bool feature,
  }) {
    // 截止日期与预计用时都是排先后时要看的依据，首页这一张一并写出；日期只写
    // 自然日，不把日期选择器写入的零点显示成具体时刻。
    final label = [
      '待开始',
      if (item.dueAt != null) '截止 ${dateText(item.dueAt)}',
      if (item.estMinutes != null) '约 ${item.estMinutes} 分钟',
    ].join(' · ');
    return _activityCard(
      theme,
      item,
      label: label,
      note: item.note,
      feature: feature,
    );
  }

  /// 有原题或材料页时直接打开学习内容；只有说明的事项仍进入事项详情。
  ///
  /// [feature] 为真的一张是首屏的主角：主色底、反白文字，开始按钮占满一行；
  /// 其余活动用普通卡片，避免一页里出现两个同样醒目的按钮。
  Widget _activityCard(
    ZhixinTheme theme,
    PlanItem item, {
    required String label,
    String? duration,
    String? note,
    required bool feature,
  }) {
    final text = note?.trim();
    final canOpen = item.isStudyStep || item.conversationId != null;
    final ink = feature ? theme.colors.onPrimary : theme.colors.onSurface;
    final soft = feature
        ? theme.colors.onPrimary.withValues(alpha: 0.82)
        : theme.colors.onSurfaceVariant;
    final primaryAction = forui.FButton(
      // 主色卡片上用浅底按钮；普通卡片也用浅底，让首屏只有一个最醒目的开始。
      variant: forui.FButtonVariant.secondary,
      mainAxisSize: feature ? MainAxisSize.max : MainAxisSize.min,
      onPress: canOpen ? () => _openActivity(item) : () => _openPlanItem(item),
      prefix: Icon(canOpen ? FLucideIcons.play : FLucideIcons.calendarClock),
      child: Text(canOpen ? '开始学习' : '查看事项'),
    );
    final secondaryAction = canOpen
        ? feature
              ? forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  mainAxisSize: MainAxisSize.min,
                  style: .delta(
                    decoration: .delta([
                      .exact(
                        {.hovered, .pressed},
                        .shapeDelta(
                          color: theme.colors.onPrimary.withValues(alpha: 0.14),
                        ),
                      ),
                    ]),
                    contentStyle: .delta(
                      textStyle: .delta([
                        .all(.delta(color: theme.colors.onPrimary)),
                      ]),
                      iconStyle: .delta([
                        .all(.delta(color: theme.colors.onPrimary)),
                      ]),
                    ),
                  ),
                  onPress: () => _openPlanItem(item),
                  prefix: const Icon(FLucideIcons.calendarClock),
                  child: const Text('查看事项'),
                )
              : forui.FButton(
                  variant: forui.FButtonVariant.outline,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => _openPlanItem(item),
                  prefix: const Icon(FLucideIcons.calendarClock),
                  child: const Text('查看事项'),
                )
        : null;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(FLucideIcons.clock, size: 16, color: soft),
            SizedBox(width: theme.space.tight),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.text.labelLarge.copyWith(
                  color: soft,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            if (duration != null)
              Text(
                duration,
                style: theme.text.labelLarge.copyWith(color: soft),
              ),
          ],
        ),
        SizedBox(height: theme.space.sm),
        Text(
          item.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: (feature ? theme.text.titleLarge : theme.text.titleMedium)
              .copyWith(color: ink),
        ),
        if (text != null && text.isNotEmpty) ...[
          SizedBox(height: theme.space.tight),
          Text(
            '说明：$text',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.text.bodySmall.copyWith(color: soft),
          ),
        ],
        SizedBox(height: theme.space.lg),
        if (feature)
          // 开始按钮与文字入口同一行：首屏的主角卡不再叠两层按钮。
          Row(
            children: [
              Expanded(child: primaryAction),
              if (secondaryAction != null) ...[
                SizedBox(width: theme.space.sm),
                secondaryAction,
              ],
            ],
          )
        else
          Wrap(
            spacing: theme.space.sm,
            runSpacing: theme.space.sm,
            children: [primaryAction, ?secondaryAction],
          ),
      ],
    );
    // 首屏主角是浮岛：比其余内容宽出一档、下方带主色弥散投影与一层凝光，
    // 滚动时轻微上浮；水平内边距取 page - island，卡内文字与按钮仍与其余
    // 栏目对齐。普通活动仍用 FCard。
    final Widget card;
    if (feature) {
      final inset = theme.space.page - theme.space.island;
      card = _IslandCard(
        key: const ValueKey('now-activity-island'),
        scroll: _scroll,
        radius: theme.radius.feature,
        color: theme.colors.primary,
        dark: theme.colors.surface.computeLuminance() < 0.35,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            inset,
            theme.space.lg,
            inset,
            theme.space.lg,
          ),
          child: content,
        ),
      );
    } else {
      card = forui.FCard(
        style: forui.FCardStyleDelta.delta(
          decoration: forui.DecorationDelta.shapeDelta(
            color: theme.colors.card,
            shape: RoundedSuperellipseBorder(
              borderRadius: theme.radius.card,
              side: BorderSide(color: theme.colors.outlineVariant),
            ),
          ),
          padding: forui.EdgeInsetsGeometryDelta.value(
            EdgeInsets.all(theme.space.lg),
          ),
        ),
        builder: (context, style, child) =>
            Padding(padding: style.padding, child: child),
        child: content,
      );
    }
    return Padding(
      padding: EdgeInsets.only(bottom: theme.space.sm),
      child: card,
    );
  }

  Future<void> _openActivity(PlanItem item) async {
    await openPlanItem(context, item);
  }

  Future<void> _openPlanItem(PlanItem item) async {
    await openPlanDetail(context, item.id);
  }
}

/// 首页主角卡片：主色浮岛，带一层主色弥散投影与一层凝光。
///
/// 浮岛比其余内容宽出一档（左右各 [ZhixinSpace.island]），圆角取 feature
/// 一档；底色是主色渐变，左上叠一层白色径向高光，深色下把高光压低，避免
/// 主色发灰。滚动时整卡上浮最多 6 个逻辑像素，只改合成层，不重画卡内内容。
class _IslandCard extends StatelessWidget {
  const _IslandCard({
    super.key,
    required this.child,
    required this.color,
    required this.radius,
    required this.dark,
    this.scroll,
  });

  final Widget child;
  final Color color;
  final BorderRadius radius;
  final bool dark;
  final ScrollController? scroll;

  /// 渐变与投影按“主色 + 深浅”缓存：主题色只有六个，深浅各一，最多 12 份；
  /// 切换主题、重建页面时不再逐次新建渐变与阴影对象。
  static final Map<
    (int, bool),
    ({LinearGradient base, RadialGradient glow, BoxShadow shadow})
  >
  _decorations = {};

  static ({LinearGradient base, RadialGradient glow, BoxShadow shadow})
  _decorationFor(Color color, bool dark) {
    const white = Color(0xFFFFFFFF);
    return (
      base: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color.lerp(color, white, 0.16)!,
          color,
          Color.lerp(color, const Color(0xFF000000), 0.10)!,
        ],
        stops: const [0.0, 0.55, 1.0],
      ),
      glow: RadialGradient(
        center: const Alignment(-0.72, -1.05),
        radius: 1.45,
        colors: [
          white.withValues(alpha: dark ? 0.16 : 0.34),
          white.withValues(alpha: 0),
        ],
      ),
      shadow: BoxShadow(
        color: color.withValues(alpha: dark ? 0.46 : 0.30),
        blurRadius: 30,
        spreadRadius: -6,
        offset: const Offset(0, 14),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final decoration = _decorations.putIfAbsent((
      color.toARGB32(),
      dark,
    ), () => _decorationFor(color, dark));
    // 渐变、超大圆角裁剪与弥散投影都在这一层里：包一层重绘边界，滚动上浮只改
    // 图层偏移，卡面不随后续每一帧重绘。
    final card = RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: [decoration.shadow],
        ),
        child: ClipRSuperellipse(
          borderRadius: radius,
          child: Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(gradient: decoration.base),
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(gradient: decoration.glow),
                  ),
                ),
              ),
              child,
            ],
          ),
        ),
      ),
    );
    final controller = scroll;
    if (controller == null) return card;
    return AnimatedBuilder(
      animation: controller,
      child: card,
      builder: (context, child) {
        final offset = controller.hasClients ? controller.offset : 0.0;
        final lift = (offset / 220).clamp(0.0, 1.0);
        return Transform.translate(offset: Offset(0, -6 * lift), child: child);
      },
    );
  }
}

/// “继续上次”的一行：类型图标、标题、状态标签与时间，再写一句继续位置。
///
/// 原来把类型、状态、材料与时间用间隔号连成一行灰字，放不下就截断，最要紧
/// 的“有草稿”和时间常常被截掉。这里把状态拆成标签，时间单独靠右；行收进
/// 同一张 [GroupCard]，与记录、材料、安排这些列表是同一种行。
class _ContinueRow extends StatelessWidget {
  const _ContinueRow({
    required this.leading,
    required this.title,
    required this.tags,
    required this.clue,
    required this.onPress,
    this.heroTag,
    this.time,
    this.resume = false,
  });

  final Object? heroTag;
  final Widget leading;
  final String title;
  final List<Widget> tags;
  final String? time;
  final String clue;
  final bool resume;
  final VoidCallback onPress;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    return GroupRow(
      leading: leading,
      title: title,
      // 两行：标题与时间在上；标签与继续位置并在下一行，放不下时换行。
      titleWidget: Row(
        children: [
          Expanded(
            child: heroTag == null
                ? Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)
                : ZhixinHero(
                    tag: heroTag!,
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
          ),
          if (time != null) ...[
            SizedBox(width: theme.space.sm),
            Text(time!, style: muted),
          ],
        ],
      ),
      subtitleWidget: Padding(
        padding: EdgeInsets.only(top: theme.space.xs),
        child: Wrap(
          spacing: theme.space.tight,
          runSpacing: theme.space.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ...tags,
            Text(clue, maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
      suffix: Icon(
        resume ? FLucideIcons.play : FLucideIcons.chevronRight,
        size: 16,
        color: resume ? theme.colors.attention : theme.colors.onSurfaceVariant,
      ),
      onPress: onPress,
    );
  }
}

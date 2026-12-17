import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material;

import '../../app_scope.dart';
import '../../application/learning_service.dart';
import '../../application/plan_search.dart';
import '../../application/plan_service.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/material.dart';
import '../../domain/models/question.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart' show monthDay;
import '../../domain/rules/time_policy.dart';
import '../design/theme.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/zhixin_ticks.dart';
import '../design/zhixin_toast.dart';
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import '../shared/goal_picker.dart';
import '../shared/live_view.dart';
import '../shared/workspace_widgets.dart';
import 'navigation.dart';
import 'plan_actions.dart';
import 'plan_rows.dart';
import 'question_capture_button.dart';

/// 学习目标页：目标名、截止日期、掌握度分布、抽查与筛选知识点、本目标事项、
/// 材料与最近讨论；暂停、恢复与结束在右上角菜单里。
///
/// 四份数据合在一条流里：目标与事项走 `watchOverview(goalId:)`，题目掌握度与
/// 最近讨论走学习记录订阅，材料走 `watchList(goalId:)`。任意一份变化都重画
/// 整页；暂停或结束后数据由订阅自动带回，不删除目标与已有内容。
class GoalPage extends StatefulWidget {
  const GoalPage({super.key, required this.goalId});

  final String goalId;

  @override
  State<GoalPage> createState() => _GoalPageState();
}

/// 目标页一次读回的数据。
class _GoalData {
  const _GoalData({
    required this.overview,
    required this.view,
    required this.materials,
  });

  final PlanOverview overview;
  final RecordsView view;
  final List<Material> materials;
}

/// 右上角菜单里的目标状态命令。
enum _GoalMenu { pause, resume, close, edit, delete }

class _GoalPageState extends State<GoalPage> with FailureReporting<GoalPage> {
  Stream<_GoalData>? _stream;

  /// 最近一份数据；菜单要按当前目标状态给出可选项。
  _GoalData? _data;

  /// 首读或重读失败时的说明；已经读出的内容保持不动。
  String? _error;

  /// 抽查时保留的知识点筛选；为空表示整个目标。
  String? _tagId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _stream ??= _watch();
  }

  /// 把目标、题目/讨论、材料合并成一条流；任意一份出错都交给 LiveView。
  Stream<_GoalData> _watch() {
    final scope = AppScope.of(context);
    final plan = scope.study.plan;
    final learning = scope.chat.learning;
    final materials = scope.library.material;
    PlanOverview? overview;
    RecordsView? view;
    List<Material>? materialList;
    final subscriptions = <StreamSubscription<Object?>>[];
    late final StreamController<_GoalData> controller;
    var closed = false;

    void fail(Object error, StackTrace stack) {
      if (!closed) controller.addError(error, stack);
    }

    void emit() {
      if (closed || overview == null || view == null || materialList == null) {
        return;
      }
      controller.add(
        _GoalData(overview: overview!, view: view!, materials: materialList!),
      );
    }

    controller = StreamController<_GoalData>(
      onListen: () {
        subscriptions.add(
          plan.watchOverview(filter: PlanFilter(goalId: widget.goalId)).listen((
            data,
          ) {
            overview = data;
            emit();
          }, onError: fail),
        );
        subscriptions.add(
          learning
              .watchRecords(
                filter: RecordsFilter(goalId: widget.goalId),
                // 掌握度分布要数这个目标下的全部题目；最近讨论只取前三条。
                limit: 500,
              )
              .listen((data) {
                view = data;
                emit();
              }, onError: fail),
        );
        subscriptions.add(
          materials.watchList(goalId: widget.goalId).listen((data) {
            materialList = data;
            emit();
          }, onError: fail),
        );
      },
      onCancel: () async {
        closed = true;
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
        subscriptions.clear();
      },
    );
    return controller.stream;
  }

  void _onData(_GoalData data) {
    _data = data;
    _error = null;
  }

  void _onReadError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取目标',
    kind: 'goal_read',
    kept: '已经读出的内容保持不变',
    next: '可以在页面内重试',
    show: (message) => _error = message,
  );

  /// 首读失败后的重试：换一条新订阅，说明先收起。
  void _reload() {
    if (!mounted) return;
    setState(() {
      _error = null;
      _stream = _watch();
    });
  }

  @override
  Widget build(BuildContext context) {
    return DetailScaffold(
      header: ZhixinHeader(
        title: const Text('目标'),
        showBack: true,
        actions: [
          ZhixinHeaderAction(
            key: const ValueKey('goal-more-entry'),
            icon: FLucideIcons.ellipsis,
            tooltip: '更多目标操作',
            onPressed: _openMoreMenu,
          ),
        ],
      ),
      child: LiveView<_GoalData>(
        stream: _stream,
        onData: _onData,
        onError: _onReadError,
        builder: (context, data, loading) {
          if (data == null) {
            return loading && _error == null
                ? _loading(context)
                : _errorView(context);
          }
          return _loaded(context, data);
        },
      ),
    );
  }

  Widget _loading(BuildContext context) {
    final theme = context.zhixin;
    return ListView(
      padding: theme.space.scrollInsets(context, top: theme.space.lg),
      children: const [ListSkeleton(rows: 3)],
    );
  }

  Widget _errorView(BuildContext context) {
    final theme = context.zhixin;
    return ListView(
      padding: theme.space.scrollInsets(context, top: theme.space.lg),
      children: [
        InlineNotice(message: _error ?? '目标读取失败，请重试。', onRetry: _reload),
      ],
    );
  }

  /// 页面写入动作；与安排页用同一份 [PlanActions]。
  PlanActions _actions(_GoalData data) {
    final goals = data.overview.goals;
    return PlanActions(
      context: context,
      week: data.overview,
      goalName: (goalId) => goalNameOf(goals, goalId),
      openStudy: openPlanItem,
      redo: (context, item) {
        final questionId = item.questionId;
        if (questionId == null) return Future.value();
        return openLearning(
          context,
          questionId,
          planItemId: item.id,
          reviewMode: true,
          startRedo: true,
        );
      },
      captureForItem: (context, item) => captureQuestion(
        context,
        planItemId: item.id,
        onOpenLearning: (id) => openLearning(context, id, planItemId: item.id),
      ),
      openDiscussion: openDiscussion,
      startReview: (goal) async {
        final ids = await AppScope.of(context).chat.learning
            .activeReviewIds(goalId: goal.id);
        if (!mounted) return;
        if (ids.isEmpty) {
          showToast(context, '这个目标下还没有可抽查的题目。');
          return;
        }
        await openReviewRound(context, ids);
      },
    );
  }

  /// 抽查：题号来自 `activeReviewIds(goalId:, tagIds:)`；没有题目时只提示。
  Future<void> _startReview(_GoalData data) async {
    final tagId = _tagId;
    final ids = await AppScope.of(context).chat.learning
        .activeReviewIds(goalId: widget.goalId, tagIds: [?tagId]);
    if (!mounted) return;
    if (ids.isEmpty) {
      showToast(
        context,
        tagId == null ? '这个目标下还没有可抽查的题目。' : '没有符合所选知识点的题目，先放宽知识点再试。',
      );
      return;
    }
    await openReviewRound(context, ids, kind: LearningRoundKind.active);
  }

  /// 筛选知识点：单选，选完保留在页面上，抽查时一起带上。
  Future<void> _pickTag(RecordsView view) async {
    final tags = view.tags;
    final picked = await showZhixinSheet<({String? id})>(
      context: context,
      title: '筛选知识点',
      subtitle: '抽查只从所选知识点的题目里出题；选择后保留在这里。',
      detents: const [0.6, 0.9],
      builder: (sheet) => ZhixinSheetList(
        children: [
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('goal-tag-all'),
                title: '全部知识点',
                selected: _tagId == null,
                onPress: () => Navigator.of(sheet).pop((id: null)),
              ),
              for (final tag in tags)
                ZhixinSheetOption(
                  key: ValueKey('goal-tag-${tag.id}'),
                  title: tag.name,
                  selected: _tagId == tag.id,
                  onPress: () => Navigator.of(sheet).pop((id: tag.id)),
                ),
            ],
          ),
          if (tags.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: EmptyHint(message: '这个目标下的题目还没有知识点标签，可以在题目页补充。'),
            ),
        ],
      ),
    );
    if (!mounted || picked == null) return;
    setState(() => _tagId = picked.id);
  }

  /// 右上角菜单：暂停、恢复与结束目标；确认与回执沿用 [PlanActions]。
  Future<void> _openMoreMenu() async {
    final data = _data;
    if (data == null) return;
    LearningGoal? goal;
    for (final entry in data.overview.goals) {
      if (entry.id == widget.goalId) goal = entry;
    }
    if (goal == null) return;
    final current = goal;
    final actions = _actions(data);
    final command = await showZhixinSheet<_GoalMenu>(
      context: context,
      title: '更多目标操作',
      subtitle: current.title,
      detents: const [0.42, 0.7],
      builder: (sheet) => ZhixinSheetList(
        children: [
          GroupCard(
            children: [
              if (current.active)
                ZhixinSheetOption(
                  key: const ValueKey('goal-menu-pause'),
                  title: '暂停目标',
                  subtitle: '暂停后暂不接受新内容，可以恢复',
                  onPress: () => Navigator.of(sheet).pop(_GoalMenu.pause),
                ),
              if (!current.active)
                ZhixinSheetOption(
                  key: const ValueKey('goal-menu-resume'),
                  title: '恢复目标',
                  subtitle: '恢复为进行中，继续抽查与新建事项',
                  onPress: () => Navigator.of(sheet).pop(_GoalMenu.resume),
                ),
              if (current.status == LearningGoalStatus.active ||
                  current.status == LearningGoalStatus.paused)
                ZhixinSheetOption(
                  key: const ValueKey('goal-menu-close'),
                  title: '结束目标',
                  subtitle: '已有讨论、事项和学习结果都保留',
                  onPress: () => Navigator.of(sheet).pop(_GoalMenu.close),
                ),
              ZhixinSheetOption(
                key: const ValueKey('goal-menu-edit'),
                title: '编辑目标',
                subtitle: '修改名称、材料范围与截止日期',
                onPress: () => Navigator.of(sheet).pop(_GoalMenu.edit),
              ),
              ZhixinSheetOption(
                key: const ValueKey('goal-menu-delete'),
                title: '删除目标',
                subtitle: '已有内容保留并变为无归属，可以撤销',
                onPress: () => Navigator.of(sheet).pop(_GoalMenu.delete),
              ),
            ],
          ),
        ],
      ),
    );
    if (!mounted || command == null) return;
    var leave = false;
    switch (command) {
      case _GoalMenu.pause:
        leave = await actions.pauseGoal(current);
      case _GoalMenu.resume:
        await actions.resumeGoal(current);
      case _GoalMenu.close:
        leave = await actions.closeGoal(current);
      case _GoalMenu.edit:
        await actions.editGoal(current);
      case _GoalMenu.delete:
        leave = await actions.deleteGoal(current);
    }
    // 暂停、结束或删除成功后回到打开目标的入口；列表订阅会随状态变化
    // 把不再进行中的目标从筛选条移除，并把目标筛选放回“全部”。
    if (leave && mounted) Navigator.of(context).maybePop();
  }

  /// 截止日期与剩余天数；没有截止日期时写“不设截止”，逾期写已过天数。
  String _deadlineText(LearningGoal goal, DateTime now) {
    final raw = goal.targetDate?.trim() ?? '';
    final target = raw.isEmpty ? null : DateTime.tryParse(raw);
    if (target == null) return '不设截止';
    final days = naturalDay(target).difference(naturalDay(now)).inDays;
    if (days > 0) return '${monthDay(target)}截止，还有 $days 天';
    if (days == 0) return '${monthDay(target)}截止，就是今天';
    return '原定 ${monthDay(target)}截止，已过 ${-days} 天';
  }

  Widget _loaded(BuildContext context, _GoalData data) {
    final theme = context.zhixin;
    LearningGoal? goal;
    for (final entry in data.overview.goals) {
      if (entry.id == widget.goalId) goal = entry;
    }
    if (goal == null) {
      return ListView(
        padding: theme.space.scrollInsets(context, top: theme.space.lg),
        children: const [
          EmptyCard(
            icon: FLucideIcons.flag,
            title: '目标不存在',
            description: '这个目标可能已经被删除或不在本机，返回学习库查看其他目标。',
          ),
        ],
      );
    }
    final current = goal;
    final now = AppScope.of(context).timePolicy.now;
    final active = current.active;
    final counts = <QuestionMastery, int>{
      for (final mastery in const [
        QuestionMastery.unmastered,
        QuestionMastery.vague,
        QuestionMastery.basic,
        QuestionMastery.mastered,
      ])
        mastery: 0,
    };
    for (final question in data.view.questions) {
      counts[question.mastery] = (counts[question.mastery] ?? 0) + 1;
    }
    KnowledgeTag? selectedTag;
    for (final tag in data.view.tags) {
      if (tag.id == _tagId) selectedTag = tag;
    }
    final reviewCount = selectedTag == null
        ? data.view.questions.length
        : data.view.questions
              .where(
                (question) =>
                    question.tags.any((tag) => tag.id == selectedTag!.id),
              )
              .length;
    final actions = _actions(data);
    final items = data.overview.items;
    final materials = data.materials;
    final discussions = [...data.view.records]
      ..sort(
        (a, b) => (b.lastMessageAt ?? b.updatedAt ?? DateTime(1970)).compareTo(
          a.lastMessageAt ?? a.updatedAt ?? DateTime(1970),
        ),
      );
    final recent = discussions.take(3).toList(growable: false);

    return ListView(
      padding: theme.space.scrollInsets(
        context,
        top: theme.space.lg,
        bottom: theme.space.section,
      ),
      children: [
        if (_error case final message?) ...[
          InlineNotice(message: message, onRetry: _reload),
          SizedBox(height: theme.space.md),
        ],
        Text(
          current.title,
          style: theme.text.headlineSmall.copyWith(
            fontSize: 26,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '${current.status.label} · ${_deadlineText(current, now)}',
          style: theme.text.bodyMedium.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        if (current.description.trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            current.description.trim(),
            style: theme.text.bodyMedium.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 20),
        ZhixinMasteryDistribution(counts: counts),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: forui.FButton(
                key: const ValueKey('goal-review-button'),
                onPress: active ? () => _startReview(data) : null,
                child: Text(reviewCount > 0 ? '抽查 $reviewCount 道' : '开始抽查'),
              ),
            ),
            const SizedBox(width: 12),
            Flexible(
              child: _PillButton(
                key: const ValueKey('goal-tag-filter'),
                label: selectedTag == null
                    ? '筛选知识点'
                    : '知识点：${selectedTag.name}',
                onTap: () => _pickTag(data.view),
              ),
            ),
          ],
        ),
        if (selectedTag != null) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  '当前知识点：${selectedTag.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: planMetaStyle(theme),
                ),
              ),
              _TextLink(
                key: const ValueKey('goal-tag-clear'),
                label: '清除',
                onTap: () => setState(() => _tagId = null),
              ),
            ],
          ),
        ],
        if (!active) ...[
          const SizedBox(height: 10),
          Text(
            current.status == LearningGoalStatus.paused
                ? '目标已暂停，恢复后可以继续抽查与新建事项。'
                : '目标已结束，恢复后可以继续抽查与新建事项。',
            style: planMetaStyle(theme),
          ),
        ],
        const SizedBox(height: 28),
        _sectionHeading(
          theme,
          '事项',
          trailing: active
              ? _TextLink(
                  key: const ValueKey('goal-add-item'),
                  label: '新建',
                  onTap: () => PlanActions.createItem(
                    context,
                    goals: [
                      for (final goal in data.overview.goals)
                        if (goal.active || goal.id == current.id) goal,
                    ],
                    initialGoalId: current.id,
                  ),
                )
              : null,
        ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              active ? '这个目标下还没有事项，可以点“新建”添加一项。' : '这个目标下还没有事项。',
              style: planMetaStyle(theme),
            ),
          )
        else
          for (final item in items) ...[
            PlanItemRow(
              key: ValueKey('goal-item-${item.id}'),
              item: item,
              goalName: null,
              now: now,
              onToggle: () => actions.setStatus(
                item,
                item.done ? PlanItemStatus.todo : PlanItemStatus.done,
              ),
              onOpen: () => actions.openItem(item),
            ),
            _hairline(theme),
          ],
        if (materials.isNotEmpty) ...[
          const SizedBox(height: 28),
          _sectionHeading(
            theme,
            '材料',
            trailing: _countLabel(theme, '${materials.length} 份'),
          ),
          for (final material in materials) ...[
            MaterialProgressRow(
              key: ValueKey('goal-material-${material.id}'),
              material: material,
              onTap: () => openMaterial(context, material.id),
            ),
            _hairline(theme),
          ],
        ],
        if (recent.isNotEmpty) ...[
          const SizedBox(height: 28),
          _sectionHeading(theme, '最近讨论'),
          for (final record in recent) ...[
            _discussionRow(theme, record),
            _hairline(theme),
          ],
        ],
      ],
    );
  }

  Widget _sectionHeading(ZhixinTheme theme, String title, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Text(title, style: theme.text.titleMedium),
          const Spacer(),
          ?trailing,
        ],
      ),
    );
  }

  Widget _countLabel(ZhixinTheme theme, String label) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Text(label, style: planMetaStyle(theme)),
  );

  /// 一条最近讨论：标题、最后一条消息首行与关联题目数，点按打开讨论。
  Widget _discussionRow(ZhixinTheme theme, ConversationRecord record) {
    final title = record.title.trim().isNotEmpty
        ? record.title.trim()
        : record.displayTitle;
    final preview = ((record.preview ?? record.lastUserMessage) ?? '').trim();
    final previewLine = preview.split('\n').first.trim();
    return GestureDetector(
      key: ValueKey('goal-discussion-${record.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => openDiscussion(context, record.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ZhixinHero(
                    tag: ZhixinHeroTags.continueEntry(record.id),
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.bodyLarge.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (previewLine.isNotEmpty && previewLine != title) ...[
                    const SizedBox(height: 3),
                    Text(
                      previewLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: planMetaStyle(theme),
                    ),
                  ],
                ],
              ),
            ),
            if (record.questionCount > 0) ...[
              const SizedBox(width: 12),
              Text('${record.questionCount} 道题', style: planMetaStyle(theme)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _hairline(ZhixinTheme theme) => SizedBox(
    height: 1,
    child: ColoredBox(color: theme.colors.outlineVariant),
  );
}

/// 区块标题右侧的文字动作，例如“新建”。
class _TextLink extends StatelessWidget {
  const _TextLink({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          height: 44,
          child: Center(
            child: Text(
              label,
              style: theme.text.labelLarge.copyWith(
                fontSize: 13,
                color: theme.colors.primary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 次按钮：文字加浅底胶囊，宽度可以随可用空间收窄，长文字省略而不溢出。
class _PillButton extends StatelessWidget {
  const _PillButton({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: theme.colors.surfaceContainerHigh,
            shape: RoundedSuperellipseBorder(borderRadius: theme.radius.pill),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.text.labelLarge.copyWith(
              color: theme.colors.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../domain/models/study_plan.dart';
import 'failure_feedback.dart';
import 'live_view.dart';
import 'navigation.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_header.dart';
import 'zhixin_list_actions.dart';

/// 从首页查看全部系统学习计划与进度。
///
/// 这是从底栏一级页推入的二级页，用 [DetailScaffold]：键盘弹出时内容让出一次
/// 高度，标题栏与版心也和其他详情页一致。
class StudyPlanListPage extends StatefulWidget {
  const StudyPlanListPage({super.key, required this.onOpenMaterials});

  final VoidCallback onOpenMaterials;

  @override
  State<StudyPlanListPage> createState() => _StudyPlanListPageState();
}

class _StudyPlanListPageState extends State<StudyPlanListPage> {
  final ScrollController _scroll = ScrollController();
  Stream<List<StudyPlan>>? _plans;
  String? _error;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _plans ??= AppScope.of(context).study.systemPlan.watchList();
  }

  void _retry() => setState(() {
    _error = null;
    _plans = AppScope.of(context).study.systemPlan.watchList();
  });

  /// 打开一份计划；列表里的整行、左滑与长按菜单都走这一个入口。
  void _open(StudyPlan plan) => openStudyPlan(context, plan.id);

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: const ZhixinHeader(title: Text('系统学习'), showBack: true),
      child: LiveView<List<StudyPlan>>(
        stream: _plans,
        onData: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onError: (error, stack) {
          final message = describeFailure(
            context,
            error,
            stack,
            action: '读取系统学习计划',
            kind: 'study_plan_list_read',
          );
          setState(() => _error = message);
        },
        builder: (context, plans, loading) {
          final waiting = plans == null && _error == null && loading;
          return FadeIn(
            trigger: waiting,
            playOnInit: false,
            child: waiting
                ? Padding(
                    padding: theme.space.scrollInsets(context),
                    child: const ListSkeleton(rows: 3),
                  )
                : ListView(
                    controller: _scroll,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: theme.space.scrollInsets(context),
                    children: [
                      if (_error case final message?)
                        InlineNotice(message: message, onRetry: _retry),
                      if (plans?.isEmpty ?? false)
                        EmptyCard(
                          icon: FLucideIcons.route,
                          title: '还没有学习计划',
                          description: '从材料的指定页开始，按步骤保存学习进度。',
                          action: forui.FButton(
                            mainAxisSize: MainAxisSize.min,
                            onPress: () {
                              Navigator.of(context).pop();
                              widget.onOpenMaterials();
                            },
                            child: const Text('选择学习材料'),
                          ),
                        )
                      else if (plans != null)
                        // 一份计划一行，同一张卡片、行间发丝线；行尾不再各带箭头之外的
                        // 间距，滚动时整组一起移动。
                        GroupCard(
                          children: [for (final plan in plans) _planRow(plan)],
                        ),
                    ],
                  ),
          );
        },
      ),
    );
  }

  /// 一行计划：图标、标题、状态与进度，长按可预览，左滑直接打开。
  ///
  /// 标题套 [ZhixinHero]，标签与 [study_plan_page] 顶栏同名，打开时标题从这一行
  /// 飞过去；行的其余部分留在原位，飞行的只是标题文字。
  Widget _planRow(StudyPlan plan) {
    final subtitle = [
      plan.statusLabel,
      plan.progressLabel,
      if (plan.nextStepTitle case final step? when plan.open) '下一步：$step',
    ].join(' · ');
    return ZhixinInteractiveRow(
      rowKey: ValueKey('study-plan-row-${plan.id}'),
      clipRadius: BorderRadius.zero,
      previewTitle: plan.title,
      previewSubtitle: subtitle,
      contextActions: [
        ZhixinContextAction(
          label: plan.open ? '继续学习' : '打开学习计划',
          icon: FLucideIcons.route,
          onSelected: () => _open(plan),
        ),
      ],
      trailingSwipe: ZhixinSwipeAction(
        label: '打开',
        icon: FLucideIcons.chevronRight,
        onTriggered: () => _open(plan),
      ),
      child: GroupRow(
        icon: FLucideIcons.route,
        title: plan.title,
        titleWidget: ZhixinHero(
          tag: ZhixinHeroTags.continueEntry(plan.id),
          child: Text(plan.title),
        ),
        subtitle: subtitle,
        onPress: () => _open(plan),
      ),
    );
  }
}

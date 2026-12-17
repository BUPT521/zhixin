import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/conversation.dart';
import '../../domain/models/study.dart';
import 'focus_timer_sheet.dart';
import '../design/haptics.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_menu.dart';

/// 讨论页精简顶栏：标题居中，右侧收纳「开始作答 / 继续作答」与更多操作菜单。
class DiscussionHeader extends StatelessWidget {
  const DiscussionHeader({
    super.key,
    required this.startNew,
    required this.heroConversationId,
    required this.record,
    required this.hasMessages,
    required this.sending,
    required this.answering,
    this.onTrack,
    required this.onStartAnswering,
    required this.onShowSource,
    required this.onStartStudyPlan,
    required this.onEnd,
  });

  final bool startNew;
  final String? heroConversationId;
  final ConversationRecord? record;
  final bool hasMessages;
  final bool sending;
  final bool answering;
  final VoidCallback? onTrack;
  final VoidCallback onStartAnswering;
  final VoidCallback onShowSource;
  final VoidCallback onStartStudyPlan;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final recordTitle = record?.title.trim();
    final label = (recordTitle != null && recordTitle.isNotEmpty)
        ? recordTitle
        : (startNew ? '新讨论' : '继续讨论');
    final title = Text(label, maxLines: 1, overflow: TextOverflow.ellipsis);
    final heroId = heroConversationId;
    final menuItems = _menuItems();

    return ZhixinHeader(
      title: heroId == null
          ? title
          : ZhixinHero(tag: ZhixinHeroTags.continueEntry(heroId), child: title),
      showBack: true,
      actions: [
        if (onTrack != null)
          ZhixinHeaderButton(label: '跟踪进度', onPressed: onTrack)
        else if (hasMessages)
          ZhixinHeaderButton(
            label: (record?.questionCount ?? 0) > 0 ? '继续作答' : '开始作答',
            onPressed: sending || answering ? null : onStartAnswering,
            prefix: answering
                ? const forui.FCircularProgress(
                    size: forui.FCircularProgressSizeVariant.sm,
                  )
                : const Icon(FLucideIcons.notebookPen, size: 15),
          ),
        if (menuItems.isNotEmpty) moreMenu(items: menuItems, label: '更多讨论操作'),
      ],
    );
  }

  List<ZhixinMenuItem> _menuItems() {
    final current = record;
    if (current == null) return const [];
    return [
      if (current.hasMaterial)
        ZhixinMenuItem(label: '查看原文', onSelected: onShowSource),
      if (current.hasMaterial)
        ZhixinMenuItem(
          label: '系统学习',
          enabled: !sending,
          onSelected: onStartStudyPlan,
        ),
      if (current.open)
        ZhixinMenuItem(label: '结束讨论', enabled: !sending, onSelected: onEnd),
    ];
  }
}

/// 讨论页顶部的单行轻量上下文胶囊条：目标、材料、讨论内查找与结束状态。
///
/// 采用单行横向轻滑胶囊代替原先的多行换行状态栏，显著降低顶部视觉占位，
/// 窄屏上不会折成三行挤压聊天区。
class DiscussionContextBar extends StatelessWidget {
  const DiscussionContextBar({
    super.key,
    required this.record,
    required this.goals,
    required this.hasMessages,
    required this.sending,
    required this.searchOpen,
    required this.onChooseGoal,
    required this.onChooseMaterial,
    required this.onOpenSearch,
  });

  final ConversationRecord record;
  final List<LearningGoal> goals;
  final bool hasMessages;
  final bool sending;
  final bool searchOpen;
  final VoidCallback onChooseGoal;
  final VoidCallback onChooseMaterial;
  final VoidCallback onOpenSearch;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final goal = record.goalId == null
        ? null
        : goals.where((item) => item.id == record.goalId).firstOrNull;
    final hasMaterial = record.hasMaterial;

    return SizedBox(
      width: double.infinity,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.page,
          vertical: theme.space.xs + 2,
        ),
        child: Row(
          children: [
            // 专注胶囊放在最前：单行横向滚动时它始终在屏幕内，运行中的读数不会被
            // 目标与材料名称挤出可见区域。
            const FocusTimerCapsule(),
            SizedBox(width: theme.space.xs),
            _ContextPill(
              icon: FLucideIcons.flag,
              label: goal?.title ?? '选择目标',
              active: goal != null,
              onTap: sending ? null : onChooseGoal,
            ),
            SizedBox(width: theme.space.xs),
            _ContextPill(
              icon: FLucideIcons.bookOpen,
              label: hasMaterial ? record.materialLabel : '选择材料',
              active: hasMaterial,
              onTap: sending ? null : onChooseMaterial,
            ),
            if (hasMessages) ...[
              SizedBox(width: theme.space.xs),
              _ContextPill(
                key: const ValueKey('discussion-search-open'),
                icon: FLucideIcons.search,
                label: '查找',
                active: searchOpen,
                onTap: searchOpen ? null : onOpenSearch,
              ),
            ],
            if (!record.open) ...[
              SizedBox(width: theme.space.xs),
              const StatusTag(
                '已结束',
                tone: TagTone.muted,
                icon: FLucideIcons.circleCheck,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ContextPill extends StatelessWidget {
  const _ContextPill({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final light = context.isLight;
    final bg = active ? colors.primarySoft : colors.card;
    final fg = active ? colors.primary : colors.onSurfaceVariant;
    final borderColor = active
        ? colors.primary.withValues(alpha: 0.28)
        : colors.outlineVariant;

    return PressFeedback.scale(
      scale: 0.96,
      enabled: onTap != null,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          onTap: onTap == null
              ? null
              : () {
                  ZhixinHaptics.selection();
                  onTap!();
                },
          borderRadius: theme.radius.pill,
          child: AnimatedContainer(
            duration: context.motionOf(theme.motion.fast),
            curve: theme.motion.move,
            padding: EdgeInsets.symmetric(
              horizontal: theme.space.sm + 3,
              vertical: 6,
            ),
            decoration: ShapeDecoration(
              color: bg,
              shape: RoundedSuperellipseBorder(
                borderRadius: theme.radius.pill,
                side: BorderSide(color: borderColor, width: 0.5),
              ),
              shadows: light && !context.reduceTransparency
                  ? [
                      BoxShadow(
                        color: colors.onSurface.withValues(alpha: 0.03),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: fg),
                const SizedBox(width: 5),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.text.labelMedium.copyWith(color: fg),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

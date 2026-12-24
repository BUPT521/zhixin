import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/conversation.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/text.dart';
import '../design/haptics.dart';
import '../design/theme.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_menu.dart';

/// 讨论页精简顶栏：标题居中，右侧只留更多操作菜单。
class DiscussionHeader extends StatelessWidget {
  const DiscussionHeader({
    super.key,
    required this.startNew,
    required this.heroConversationId,
    required this.record,
    required this.hasMessages,
    required this.sending,
    required this.onShowSource,
    this.onOpenSearch,
    this.searchOpen = false,
    this.inlineContext,
  });

  /// 手机横屏时并进标题行的上下文胶囊（[DiscussionContextBar] 的单行形态）；
  /// 为空时胶囊照旧在标题栏下方单独一行。
  final Widget? inlineContext;

  final bool startNew;
  final String? heroConversationId;
  final ConversationRecord? record;
  final bool hasMessages;
  final bool sending;

  final VoidCallback onShowSource;
  final VoidCallback? onOpenSearch;
  final bool searchOpen;

  @override
  Widget build(BuildContext context) {
    final recordTitle = record?.title.trim();
    final label = (recordTitle != null && recordTitle.isNotEmpty)
        ? recordTitle
        : (startNew ? '新讨论' : '继续讨论');
    final title = Text(label, maxLines: 1, overflow: TextOverflow.ellipsis);
    final heroId = heroConversationId;
    final menuItems = _menuItems();
    final heroTitle = heroId == null
        ? title
        : ZhixinHero(tag: ZhixinHeroTags.continueEntry(heroId), child: title);
    final inline = inlineContext;

    return ZhixinHeader(
      title: inline == null
          ? heroTitle
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(flex: 2, child: heroTitle),
                const SizedBox(width: 12),
                Flexible(flex: 3, child: inline),
              ],
            ),
      showBack: true,
      actions: [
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
      if (onOpenSearch != null && hasMessages)
        ZhixinMenuItem(
          label: '查找讨论',
          enabled: !searchOpen,
          onSelected: onOpenSearch,
        ),
    ];
  }
}

/// 讨论页顶部的单行轻量上下文胶囊条：标签与材料。
///
/// 采用单行横向轻滑胶囊代替原先的多行换行状态栏，显著降低顶部视觉占位，
/// 窄屏上不会折成三行挤压聊天区。
///
/// 新讨论在发出第一条消息之前也显示这一行：标签与材料先记在页面上，随第一条
/// 消息一起写进新记录，回答从第一句起就按所选材料取上下文。讨论内查找只在
/// 更多菜单里给一处入口，这一行不再重复。
///
/// 求助线程（`conversation.attempt_id` 非空）在最前面补两枚胶囊：本题的题干
/// （点按打开题目页）与题目的来源讨论（链接指向的讨论已删除时写“来源已删除”）。
class DiscussionContextBar extends StatelessWidget {
  const DiscussionContextBar({
    super.key,
    required this.tags,
    required this.materialLabel,
    required this.sending,
    required this.onChooseGoal,
    required this.onChooseMaterial,
    this.helpStem,
    this.onOpenHelpQuestion,
    this.originTitle,
    this.onOpenOrigin,
    this.originMissing = false,
    this.inline = false,
  });

  /// 并进标题行时的形态：不铺满整行、不带页边距，内容放不下时仍可横向轻滑。
  final bool inline;

  /// 当前标签；新讨论是发送前选好的标签。第一枚胶囊写前两个名称。
  final List<Tag> tags;

  /// 关联材料的名称；为空表示还没有材料。
  final String? materialLabel;

  final bool sending;
  final VoidCallback onChooseGoal;
  final VoidCallback onChooseMaterial;

  /// 求助线程对应题目的题干；自由讨论为空。
  final String? helpStem;
  final VoidCallback? onOpenHelpQuestion;

  /// 求助线程题目的来源讨论标题；没有来源链接（或已删除）时为空。
  final String? originTitle;
  final VoidCallback? onOpenOrigin;

  /// 题目带有来源讨论链接，但那条讨论已被删除。
  final bool originMissing;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final tagLabel = tags.isEmpty
        ? null
        : tags.take(2).map((tag) => tag.title).join('、');
    final material = materialLabel?.trim();
    final hasMaterial = material != null && material.isNotEmpty;
    final stem = helpStem?.trim() ?? '';
    final hasHelpThread = stem.isNotEmpty;
    final origin = originTitle?.trim() ?? '';

    return SizedBox(
      width: inline ? null : double.infinity,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: inline
            ? EdgeInsets.zero
            : EdgeInsets.symmetric(
                horizontal: theme.space.page,
                vertical: theme.space.xs + 2,
              ),
        child: Row(
          children: [
            if (hasHelpThread) ...[
              _ContextPill(
                icon: FLucideIcons.messageCircleQuestionMark,
                label: '本题求助：${truncateCodePoints(stem, 18)}',
                active: true,
                onTap: onOpenHelpQuestion,
              ),
              SizedBox(width: theme.space.xs),
            ],
            if (originMissing) ...[
              _ContextPill(
                icon: FLucideIcons.ban,
                label: '来源已删除',
                active: false,
                onTap: null,
              ),
              SizedBox(width: theme.space.xs),
            ] else if (origin.isNotEmpty) ...[
              _ContextPill(
                icon: FLucideIcons.messageCircle,
                label: '来源讨论：${truncateCodePoints(origin, 18)}',
                active: true,
                onTap: onOpenOrigin,
              ),
              SizedBox(width: theme.space.xs),
            ],
            _ContextPill(
              icon: FLucideIcons.flag,
              label: tagLabel == null
                  ? '选择标签'
                  : '标签：$tagLabel${tags.length > 2 ? ' 等 ${tags.length} 个' : ''}',
              active: tagLabel != null,
              onTap: sending ? null : onChooseGoal,
            ),
            SizedBox(width: theme.space.xs),
            _ContextPill(
              icon: FLucideIcons.bookOpen,
              label: hasMaterial ? material : '选择材料',
              active: hasMaterial,
              onTap: sending ? null : onChooseMaterial,
            ),
          ],
        ),
      ),
    );
  }
}

class _ContextPill extends StatelessWidget {
  const _ContextPill({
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
    final bg = active ? colors.primarySoft : colors.surfaceContainerHigh;
    final fg = active ? colors.primary : colors.onSurfaceVariant;
    final activate = onTap == null
        ? null
        : () {
            ZhixinHaptics.selection();
            onTap!();
          };

    return Semantics(
      container: true,
      button: true,
      selected: active,
      enabled: onTap != null,
      label: label,
      onTap: activate,
      excludeSemantics: true,
      child: PressFeedback.scale(
        enabled: onTap != null,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            onTap: activate,
            borderRadius: theme.radius.pill,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Center(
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
                    ),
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
          ),
        ),
      ),
    );
  }
}

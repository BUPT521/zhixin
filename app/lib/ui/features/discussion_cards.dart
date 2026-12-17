import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../application/buddy_actions.dart';
import '../../application/discussion_service.dart';
import '../../application/memory_view.dart';
import '../../domain/models/buddy_protocol.dart';
import '../../domain/models/memory.dart' show MemorySourceKind;
import 'discussion_message.dart';
import '../shared/workspace_widgets.dart';

/// 讨论里三类卡片共用的外边距：与消息列同宽，左右对齐页面边距。
EdgeInsets discussionCardMargin(ZhixinTheme theme) => EdgeInsets.fromLTRB(
  theme.space.page,
  theme.space.xs,
  theme.space.page,
  theme.space.xs,
);

/// 一条记忆：待确认时给出“记下”与“不记”，已经写入时给出“撤销”。
///
/// 卡片只负责展示与转发操作，写入、忽略与撤销仍由讨论页调用用例层完成。
class MemoryCard extends StatelessWidget {
  const MemoryCard({
    super.key,
    required this.item,
    required this.onAccept,
    required this.onDismiss,
    required this.onUndo,
  });

  final MemoryItemView item;
  final VoidCallback onAccept;
  final VoidCallback onDismiss;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final draft = item.draft;
    final pending = item.pending;
    final action = draft.action;
    // 来源用领域标签：卡片与记忆页对同一条记忆说同一个词。
    final source =
        (draft.source == MemorySource.user
                ? MemorySourceKind.user
                : MemorySourceKind.conversation)
            .label;
    final valid = draft.validLabel;
    final title = pending
        ? switch (action) {
            MemoryCardAction.add => '记忆建议',
            MemoryCardAction.update => '修改记忆',
            MemoryCardAction.delete => '删除记忆',
          }
        : switch (action) {
            MemoryCardAction.add => '已记下',
            MemoryCardAction.update => '已修改',
            MemoryCardAction.delete => '已删除',
          };
    return DiscussionCard(
      margin: discussionCardMargin(theme),
      icon: pending ? FLucideIcons.bookmarkPlus : FLucideIcons.bookmark,
      title: title,
      status: pending ? '待确认' : null,
      iconTone: pending ? TagTone.attention : TagTone.accent,
      statusTone: pending ? TagTone.attention : TagTone.neutral,
      children: [
        // 修改与删除都带上原文：用户要在卡片上看出改的是哪一条、删的是什么。
        if (action == MemoryCardAction.delete)
          Text(
            '将删除：${draft.content}',
            key: const ValueKey('memory-card-target'),
            style: theme.text.bodyMedium,
          )
        else ...[
          if (action == MemoryCardAction.update &&
              (draft.previousContent ?? '').isNotEmpty) ...[
            Text(
              '原文：${draft.previousContent}',
              key: const ValueKey('memory-card-previous'),
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            SizedBox(height: theme.space.xs),
          ],
          Text(draft.content, style: theme.text.bodyMedium),
        ],
        if (pending && draft.tooLong) ...[
          SizedBox(height: theme.space.xs),
          // 超长不截半句，也不悄悄丢卡片：写明没有保存，用户可以删减后再点“记下”。
          Text(
            '记忆内容超过 $memoryContentLimit 字，未保存。',
            key: const ValueKey('memory-card-too-long'),
            style: theme.text.bodySmall.copyWith(color: theme.colors.error),
          ),
        ],
        SizedBox(height: theme.space.xs),
        Text(
          '${draft.isPinned ? '常驻 · ' : ''}$source · $valid',
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        SizedBox(height: theme.space.gap),
        AnimatedSwitcher(
          duration: context.motionOf(theme.motion.fast),
          switchInCurve: theme.motion.enter,
          switchOutCurve: theme.motion.exit,
          layoutBuilder: (current, _) => current ?? const SizedBox.shrink(),
          child: Wrap(
            key: ValueKey(pending),
            spacing: theme.space.sm,
            children: [
              if (pending) ...[
                forui.FButton(
                  variant: action == MemoryCardAction.delete
                      ? forui.FButtonVariant.destructive
                      : forui.FButtonVariant.secondary,
                  mainAxisSize: MainAxisSize.min,
                  onPress: onAccept,
                  child: Text(switch (action) {
                    MemoryCardAction.add => '记下',
                    MemoryCardAction.update => '保存修改',
                    MemoryCardAction.delete => '删除',
                  }),
                ),
                forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  mainAxisSize: MainAxisSize.min,
                  onPress: onDismiss,
                  child: Text(switch (action) {
                    MemoryCardAction.add => '不记',
                    MemoryCardAction.update => '不改',
                    MemoryCardAction.delete => '保留',
                  }),
                ),
              ] else
                forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  mainAxisSize: MainAxisSize.min,
                  onPress: item.receiptId == null ? null : onUndo,
                  child: const Text('撤销'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 一条还没有接受的下一步建议；接受时由讨论页选择归属并创建学习事项。
class SuggestionCard extends StatelessWidget {
  const SuggestionCard({
    super.key,
    required this.suggestion,
    required this.onAccept,
    required this.onStart,
    required this.onDismiss,
  });

  final PendingSuggestion suggestion;
  final VoidCallback onAccept;
  final VoidCallback onStart;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final draft = suggestion.draft;
    final minutes = draft.estimatedMinutes;
    return DiscussionCard(
      margin: discussionCardMargin(theme),
      icon: FLucideIcons.calendarClock,
      title: '下一步建议',
      status: minutes != null && minutes > 0 ? '约 $minutes 分钟' : null,
      children: [
        Text(
          draft.title,
          style: theme.text.bodyMedium.copyWith(fontWeight: FontWeight.w600),
        ),
        if (draft.note != null && draft.note!.isNotEmpty) ...[
          SizedBox(height: theme.space.xs),
          Text(
            draft.note!,
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ],
        SizedBox(height: theme.space.gap),
        Wrap(
          spacing: theme.space.sm,
          runSpacing: theme.space.xs,
          children: [
            forui.FButton(
              variant: forui.FButtonVariant.secondary,
              mainAxisSize: MainAxisSize.min,
              onPress: onAccept,
              child: const Text('保存为学习事项'),
            ),
            forui.FButton(
              variant: forui.FButtonVariant.outline,
              mainAxisSize: MainAxisSize.min,
              onPress: onStart,
              child: const Text('立即开始'),
            ),
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: onDismiss,
              child: const Text('暂缓'),
            ),
          ],
        ),
      ],
    );
  }
}

/// 一条还没有收入题库的题目提案：题干、出处与建议标签一起给用户确认。
///
/// 卡片只把已持久化的提案摆出来，材料、页码与题图都按记录里的字段说明；
/// 收入题库之后提案在记录里标记已接受，卡片随之消失，改动回执单独列出。
class QuestionProposalCard extends StatelessWidget {
  const QuestionProposalCard({
    super.key,
    required this.proposal,
    required this.onAccept,
  });

  final PendingQuestionProposal proposal;
  final VoidCallback onAccept;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final draft = proposal.draft;
    final origin = [
      if (draft.pageNo != null) '第 ${draft.pageNo} 页',
      if (draft.imageHashes.isNotEmpty) '含 ${draft.imageHashes.length} 张题图',
    ].join(' · ');
    return DiscussionCard(
      margin: discussionCardMargin(theme),
      icon: FLucideIcons.squarePlus,
      title: '题目提案',
      status: '待确认',
      statusTone: TagTone.attention,
      children: [
        Text(
          draft.stem,
          key: const ValueKey('question-proposal-stem'),
          style: theme.text.bodyMedium.copyWith(fontWeight: FontWeight.w600),
        ),
        if (origin.isNotEmpty) ...[
          SizedBox(height: theme.space.xs),
          Text(
            // 材料名称由讨论页另行显示；这里只说明这道题在第几页、带几张图。
            origin,
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ],
        if (draft.suggestedTags.isNotEmpty) ...[
          SizedBox(height: theme.space.xs),
          Text(
            '知识点：${draft.suggestedTags.join('、')}',
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ],
        if (draft.referenceSolution.isNotEmpty) ...[
          SizedBox(height: theme.space.xs),
          Text(
            '参考解法：${draft.referenceSolution}',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ],
        SizedBox(height: theme.space.gap),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: forui.FButton(
            variant: forui.FButtonVariant.secondary,
            mainAxisSize: MainAxisSize.min,
            onPress: onAccept,
            child: const Text('收入题库'),
          ),
        ),
      ],
    );
  }
}

/// 本次回答实际写入的改动，每条都可以单独撤销。
class ChangeReceiptCard extends StatelessWidget {
  const ChangeReceiptCard({
    super.key,
    required this.changes,
    required this.onUndo,
  });

  final List<AppliedChange> changes;
  final ValueChanged<AppliedChange> onUndo;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DiscussionCard(
      margin: discussionCardMargin(theme),
      icon: FLucideIcons.circleCheck,
      title: '改动回执',
      children: [
        for (final (index, change) in changes.indexed) ...[
          if (index > 0) const CardDivider(gap: 0),
          Row(
            children: [
              Expanded(child: Text(change.text, style: theme.text.bodySmall)),
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: () => onUndo(change),
                child: const Text('撤销'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

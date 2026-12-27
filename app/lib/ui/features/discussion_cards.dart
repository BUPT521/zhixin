import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../shared/voice_input.dart';
import '../design/theme.dart';
import '../design/zhixin_checkbox.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_menu.dart';
import '../design/zhixin_ticks.dart';

import '../../application/buddy_actions.dart';
import '../../application/discussion_service.dart';
import '../../application/memory_view.dart';
import '../../application/user_failure.dart';
import '../../domain/models/action_receipt.dart' show ReceiptState;
import '../../domain/models/buddy_protocol.dart';
import '../../domain/models/chat_message_payload.dart' show ChatProposal;
import '../../domain/models/memory.dart' show Memory, formatMemoryValidUntil;
import '../../domain/models/memory_draft.dart';
import '../../domain/models/question.dart' show Question, QuestionMastery;
import '../shared/image_preview.dart';
import '../shared/failure_feedback.dart';
import '../shared/question_body.dart';
import '../shared/workspace_widgets.dart';

/// 讨论里各类卡片共用的外边距：与消息列同宽，左右对齐页面边距。
///
/// 卡片彼此靠留白分开，不再各自造一套外框：所有卡片用 [ZhixinRadius.card]
/// 的圆角、一像素边线、同样的内边距与底部右侧对齐的按钮。
EdgeInsets discussionCardMargin(ZhixinTheme theme) =>
    EdgeInsets.fromLTRB(theme.space.page, 12, theme.space.page, 0);

/// 卡片外壳：取全应用共用的 [ZhixinTheme.cardDecoration]，不画描边也不画投影（ADR-0165）。
class _CardSurface extends StatelessWidget {
  const _CardSurface({required this.child, this.margin, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? margin;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: margin ?? discussionCardMargin(theme),
      child: DecoratedBox(
        decoration: theme.cardDecoration,
        child: Padding(
          padding:
              padding ??
              EdgeInsets.fromLTRB(theme.space.md, 14, theme.space.md, 14),
          child: child,
        ),
      ),
    );
  }
}

/// 提案卡的共用外壳：记忆建议、题目提取与不认识种类的提案共用这一种外观。
///
/// 标题在左、补充说明在右；内容在中间；操作收在底部右侧，放不下时换行，
/// 窄屏与大字号下不会把按钮挤出卡片。卡片只负责展示与转发操作，写入、忽略、
/// 撤销仍由讨论页调用用例层完成。
class ProposalCard extends StatelessWidget {
  const ProposalCard({
    super.key,
    required this.title,
    this.hint,
    this.children = const [],
    this.actions = const [],
    this.margin,
  });

  final String title;
  final String? hint;
  final List<Widget> children;
  final List<Widget> actions;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final headerStyle = theme.text.caption.copyWith(
      color: colors.onSurfaceVariant,
    );
    return _CardSurface(
      margin: margin,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hint != null)
            LayoutBuilder(
              builder: (context, constraints) => Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: headerStyle.copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
                  SizedBox(width: theme.space.sm),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * 0.45,
                    ),
                    child: Text(
                      hint!,
                      textAlign: TextAlign.end,
                      style: headerStyle,
                    ),
                  ),
                ],
              ),
            )
          else
            Text(
              title,
              style: headerStyle.copyWith(fontWeight: FontWeight.w500),
            ),
          if (children.isNotEmpty) ...[
            SizedBox(height: theme.space.xs),
            ...children,
          ],
          if (actions.isNotEmpty) ...[
            SizedBox(height: theme.space.sm),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: theme.space.sm,
              runSpacing: theme.space.xs,
              children: actions,
            ),
          ],
        ],
      ),
    );
  }
}

/// 题目卡：题干摘要、掌握度四格与文字、进入整页作答的入口。
///
/// 讨论里已关联到这条记录的题目一张卡；纯文字讨论还没有题目时，同一张卡用
/// 讨论页里的一张题目卡：对应已经关联到这条讨论的独立题目。
class QuestionCard extends StatelessWidget {
  const QuestionCard({
    super.key,
    required this.stem,
    required this.mastery,
    required this.onAnswer,
    this.onCreateItem,
    this.imagePaths = const [],
    this.answerLabel = '去作答',
    this.margin,
    this.stemMaxLines = 4,
  });

  final String stem;

  /// 题目的掌握度，按四档刻度与文字展示。
  final QuestionMastery mastery;

  /// 题干最多显示几行。
  final int stemMaxLines;
  final VoidCallback onAnswer;

  /// 以这道题新建一条待办。
  final VoidCallback? onCreateItem;

  /// 题图在本机的路径；有图时在题干右侧显示缩略图，多张图标出余量。
  final List<String> imagePaths;

  final String answerLabel;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final hasMenu = onCreateItem != null;
    return _CardSurface(
      margin: margin,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: onAnswer,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: colors.primarySoft,
                    borderRadius: theme.radius.inline,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        FLucideIcons.circleCheck,
                        size: 13,
                        color: colors.primary,
                      ),
                      SizedBox(width: theme.space.tight),
                      Text(
                        '题目',
                        style: theme.text.caption.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colors.primary,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                if (mastery.isRated) ...[
                  ZhixinMasteryTicks(
                    mastery: mastery,
                    compact: true,
                    width: 8,
                    height: 6,
                    gap: 3,
                  ),
                  SizedBox(width: theme.space.tight),
                  Text(
                    mastery.label,
                    style: theme.text.bodySmall.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
            SizedBox(height: theme.space.xs),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    stem,
                    maxLines: stemMaxLines,
                    overflow: TextOverflow.ellipsis,
                    style: theme.text.bodyLarge.copyWith(
                      fontWeight: FontWeight.w500,
                      color: colors.onSurface,
                    ),
                  ),
                ),
                if (imagePaths.isNotEmpty) ...[
                  SizedBox(width: theme.space.sm),
                  _QuestionCardFigure(
                    path: imagePaths.first,
                    moreCount: imagePaths.length - 1,
                  ),
                ],
              ],
            ),
            SizedBox(height: theme.space.sm),
            Row(
              children: [
                forui.FButton(
                  variant: forui.FButtonVariant.secondary,
                  mainAxisSize: MainAxisSize.min,
                  onPress: onAnswer,
                  child: Text(answerLabel),
                ),
                const Spacer(),
                if (hasMenu)
                  moreMenu(
                    label: '题目操作',
                    items: [
                      ZhixinMenuItem(
                        label: '新建待办',
                        enabled: onCreateItem != null,
                        onSelected: onCreateItem,
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 题目卡右侧的题图缩略图：72 × 56 的小图，点按看原图；多张图时在角上标余量。
class _QuestionCardFigure extends StatelessWidget {
  const _QuestionCardFigure({required this.path, this.moreCount = 0});

  final String path;
  final int moreCount;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Semantics(
      button: true,
      image: true,
      label: moreCount > 0 ? '查看题图，还有 $moreCount 张' : '查看题图',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showImagePreview(context, path),
        child: PressFeedback.scale(
          child: SizedBox(
            width: 72,
            height: 56,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ImageThumbnail(path: path, width: 72, height: 56),
                if (moreCount > 0)
                  Positioned(
                    right: 4,
                    bottom: 4,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: theme.colors.onSurface.withValues(alpha: 0.72),
                        borderRadius: theme.radius.tag,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        child: Text(
                          '+$moreCount',
                          style: theme.text.labelSmall.copyWith(
                            color: theme.colors.onPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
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

/// 一条记忆：待确认时用提案卡给出“记下”与“不记”，已经写入时用回执条给出
/// “撤销”，与改动回执是同一条回执外观。
class MemoryCard extends StatelessWidget {
  const MemoryCard({
    super.key,
    required this.item,
    required this.onAccept,
    required this.onDismiss,
    required this.onUndo,
    this.onEdit,
    this.onMerge,
  });

  final MemoryItemView item;
  final VoidCallback onAccept;
  final VoidCallback onDismiss;
  final VoidCallback onUndo;

  /// 确认新增或修改前可校正内容。超长建议须先删减。
  final VoidCallback? onEdit;

  /// 命中相似旧记忆时点击合并到已有条目。
  final ValueChanged<Memory>? onMerge;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final draft = item.draft;
    final pending = item.pending;
    final action = draft.action;
    if (!pending) {
      final receipt = switch (action) {
        MemoryCardAction.add => '已记下：${draft.content}',
        MemoryCardAction.update => '已修改记忆：${draft.content}',
        MemoryCardAction.delete =>
          '已删除记忆：${draft.previousContent ?? draft.content}',
      };
      return ReceiptStrip(
        text: receipt,
        state: item.receiptState,
        onUndo: item.canUndo ? onUndo : null,
      );
    }
    // 来源用领域标签：卡片与记忆页对同一条记忆说同一个词。
    final source = draft.source == MemorySource.user ? '你说的' : '对话中整理';
    final valid = draft.validLabel;
    final previous = draft.previous;
    final pinnedChanged =
        action == MemoryCardAction.update &&
        previous != null &&
        previous.isPinned != draft.isPinned;
    final previousValid = previous == null
        ? null
        : formatMemoryValidUntil(previous.validUntil);
    final validChanged =
        action == MemoryCardAction.update &&
        previousValid != null &&
        previousValid != valid;
    final metaParts = <String>[
      if (pinnedChanged)
        '置顶：${previous.isPinned ? '是' : '否'} → ${draft.isPinned ? '是' : '否'}'
      else if (draft.isPinned)
        '置顶',
      source,
      if (validChanged) '有效期：$previousValid → $valid' else valid,
    ];
    final title = switch (action) {
      MemoryCardAction.add => '建议记住',
      MemoryCardAction.update => '建议修改记忆',
      MemoryCardAction.delete => '建议删除记忆',
    };
    final acceptLabel = draft.tooLong
        ? '编辑后记下'
        : switch (action) {
            MemoryCardAction.add => '记下',
            MemoryCardAction.update => '保存修改',
            MemoryCardAction.delete => '删除',
          };
    final dismissLabel = switch (action) {
      MemoryCardAction.add => '不记',
      MemoryCardAction.update => '不改',
      MemoryCardAction.delete => '保留',
    };
    // 单条新增记忆（非超长）收拢为紧凑确认条，减少聊天流里的卡片堆叠。
    if (action == MemoryCardAction.add && !draft.tooLong) {
      final compactMeta = <String>[
        if (draft.isPinned) '置顶',
        if (valid != '长期有效') valid,
      ];
      final similar = item.similarMemories.firstOrNull;
      return _CardSurface(
        padding: EdgeInsets.symmetric(horizontal: theme.space.md, vertical: 10),
        child: Wrap(
          key: const ValueKey('memory-compact-strip'),
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: theme.space.sm,
          runSpacing: theme.space.xs,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(draft.content, style: theme.text.bodyMedium),
                  if (compactMeta.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      compactMeta.join(' · '),
                      key: const ValueKey('memory-card-meta'),
                      style: theme.text.caption.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (similar != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      '相似记忆：${similar.content}',
                      key: const ValueKey('memory-similar-hint'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.caption.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Wrap(
              spacing: theme.space.xs,
              runSpacing: theme.space.xs,
              children: [
                forui.FButton(
                  variant: forui.FButtonVariant.primary,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: onAccept,
                  child: Text(acceptLabel),
                ),
                if (onEdit != null)
                  forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    size: forui.FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: onEdit,
                    child: const Text('先修改'),
                  ),
                if (similar != null && onMerge != null)
                  forui.FButton(
                    key: const ValueKey('memory-merge-button'),
                    variant: forui.FButtonVariant.secondary,
                    size: forui.FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => onMerge!(similar),
                    child: const Text('合并到已有记忆'),
                  ),
                forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: onDismiss,
                  child: Text(dismissLabel),
                ),
              ],
            ),
          ],
        ),
      );
    }
    return ProposalCard(
      title: title,
      hint: '待确认',
      actions: [
        forui.FButton(
          variant: action == MemoryCardAction.delete
              ? forui.FButtonVariant.destructive
              : forui.FButtonVariant.primary,
          mainAxisSize: MainAxisSize.min,
          onPress: draft.tooLong ? onEdit : onAccept,
          child: Text(acceptLabel),
        ),
        if (!draft.tooLong &&
            action == MemoryCardAction.update &&
            onEdit != null)
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: onEdit,
            child: const Text('先修改'),
          ),
        forui.FButton(
          variant: forui.FButtonVariant.ghost,
          mainAxisSize: MainAxisSize.min,
          onPress: onDismiss,
          child: Text(dismissLabel),
        ),
      ],
      children: [
        // 修改与删除都带上原文：与回执取同一个字段，前后展示一致。
        if (action == MemoryCardAction.delete)
          Text(
            '将删除：${draft.previousContent ?? draft.content}',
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
        if (draft.tooLong) ...[
          SizedBox(height: theme.space.xs),
          // 超长不截半句，也不悄悄丢卡片：写明需要编辑删减后再记下。
          Text(
            '记忆内容超过 $memoryContentLimit 字，请编辑删减后再记下。',
            key: const ValueKey('memory-card-too-long'),
            style: theme.text.bodySmall.copyWith(color: theme.colors.error),
          ),
        ],
        SizedBox(height: theme.space.xs),
        Text(
          metaParts.join(' · '),
          key: const ValueKey('memory-card-meta'),
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 本版本不认识种类或状态的提案：只读灰卡，不提供操作按钮（清单 A2/B13）。
///
/// 未知 `kind` 按“需要新版本处理”显示，已知种类的未知 `status` 按只读已处理
/// 显示；卡片只读，既不写库也不提供接受、暂缓或撤销入口。
class UnsupportedProposalCard extends StatelessWidget {
  const UnsupportedProposalCard({super.key, required this.proposal});

  final ChatProposal proposal;

  static const Map<String, String> _kindLabels = {
    'question': '题目提取',
    'memory': '记忆建议',
    'note': '转存记录',
    'operation': '操作记录',
    'tag': '建议标签',
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final knownKind = proposal.kindKnown;
    final knownStatus = proposal.statusKnown;
    final summary = proposal.summary;
    return ProposalCard(
      title: knownKind ? (_kindLabels[proposal.kind] ?? '建议') : '需要新版本处理',
      hint: knownStatus ? '只读' : '已处理',
      children: [
        if (summary.isNotEmpty) ...[
          Text(summary, style: theme.text.bodyMedium),
          SizedBox(height: theme.space.xs),
        ],
        Text(
          knownKind ? '这条建议的状态无法识别，按已处理只读展示。' : '这条建议需要新版本处理，当前版本只读展示。',
          key: const ValueKey('unsupported-proposal-note'),
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 建议标签提案里的标签名；空名、非字符串与重复项按原顺序去掉。
List<String> tagProposalNames(ChatProposal proposal) {
  final input = proposal.input;
  if (input is! Map) return const [];
  final raw = input['tags'];
  if (raw is! List) return const [];
  final names = <String>[];
  for (final tag in raw) {
    if (tag is! String) continue;
    final name = tag.trim();
    if (name.isNotEmpty && !names.contains(name)) names.add(name);
  }
  return names;
}

/// 讨论页里的建议标签提案：轻量只读行，不再占用独立的提案大卡。
///
/// 批改给出的建议标签在题目页的题卡标签栏旁确认；从讨论页打开含批改消息的
/// 求助线程时，这里只以一行细字说明建议标签与状态，不提供操作按钮。
class TagProposalCard extends StatelessWidget {
  const TagProposalCard({super.key, required this.proposal});

  final ChatProposal proposal;

  static const Map<String, String> _notes = {
    'pending': '在题目页确认',
    'accepted': '已采用',
    'dismissed': '已忽略',
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final names = tagProposalNames(proposal);
    final known = proposal.statusKnown;
    final muted = theme.text.caption.copyWith(color: colors.onSurfaceVariant);
    return Padding(
      padding: EdgeInsets.fromLTRB(theme.space.page, 8, theme.space.page, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(FLucideIcons.tag, size: 13, color: colors.onSurfaceVariant),
          SizedBox(width: theme.space.tight),
          Expanded(
            child: Text(
              '建议标签：${names.join('、')}',
              key: const ValueKey('tag-proposal-names'),
              style: muted,
            ),
          ),
          SizedBox(width: theme.space.xs),
          Text(
            known ? _notes[proposal.status]! : '只读',
            key: const ValueKey('tag-proposal-note'),
            style: muted.copyWith(
              color: colors.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ],
      ),
    );
  }
}

/// 同一提案卡中已收入题库的那一部分题目；[question] 为空表示原题已被删除。
class AcceptedProposalAsset {
  const AcceptedProposalAsset({required this.stem, this.question});

  final String stem;
  final Question? question;
}

/// 原题已从题库删除时的只读记录行：保留曾经收编的事实，不静默消失。
class DeletedQuestionRow extends StatelessWidget {
  const DeletedQuestionRow({super.key, required this.stem, this.margin});

  final String stem;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Padding(
      padding: margin ?? discussionCardMargin(theme),
      child: Row(
        children: [
          Icon(FLucideIcons.fileX, size: 14, color: colors.onSurfaceVariant),
          SizedBox(width: theme.space.xs),
          Expanded(
            child: Text(
              stem.trim().isEmpty ? '已收入题目' : stem.trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.text.caption.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
          SizedBox(width: theme.space.xs),
          Text(
            '题目已删除',
            style: theme.text.caption.copyWith(
              color: colors.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一条还没有收入题库的题目提案：题干、出处与建议标签一起给用户确认。
///
/// 同一条回答里识别出的题目合在一张提案卡里：单题直接展示主按钮与可点击编辑
/// 的题干（不再显示复选框）；多题逐题勾选，部分收入时已收编的题在同一卡内转为
/// 紧凑资产行，未勾选的保留待决。每道题可单独“改题干”“暂缓”或“追加到已有题目”。
class QuestionProposalCard extends StatefulWidget {
  const QuestionProposalCard({
    super.key,
    required this.proposals,
    required this.onAccept,
    this.acceptedRows = const [],
    this.onOpenAccepted,
    this.onRegroup,
    this.onEditStem,
    this.onDefer,
    this.onAppend,
    this.imagePath,
    this.materialTitles = const {},
    this.onRemoveImage,
  });

  final List<PendingQuestionProposal> proposals;
  final Future<void> Function(List<PendingQuestionProposal>)? onRegroup;

  /// 同一条消息里已经收进题库的提案（部分收入时原地保留为紧凑资产行）。
  final List<AcceptedProposalAsset> acceptedRows;

  /// 点按已收编的紧凑资产行时打开对应题目页。
  final ValueChanged<Question>? onOpenAccepted;

  /// 提交被勾选的题目；返回的 Future 完成前按钮保持等待，连点只提交一次。
  final Future<void> Function(List<PendingQuestionProposal> proposals) onAccept;

  /// 改某一题提案的题干；为空时不显示入口。
  final ValueChanged<PendingQuestionProposal>? onEditStem;

  /// 暂缓某一题提案；为空时不显示入口。
  final ValueChanged<PendingQuestionProposal>? onDefer;

  /// 把某一题提案追加到已有题目（只新增本次作答）；为空时不显示入口。
  final ValueChanged<PendingQuestionProposal>? onAppend;

  /// 把题图哈希解析为本机路径；为空时不渲染缩略图、改写文字数量提示。
  final String Function(String hash)? imagePath;

  /// 材料主键到标题的映射，用于在出处行展示对应材料名。
  final Map<String, String> materialTitles;

  /// 从某一道提案上移除误挂的照片；为空时不显示移除按钮。
  final void Function(PendingQuestionProposal proposal, String imageHash)?
  onRemoveImage;

  @override
  State<QuestionProposalCard> createState() => _QuestionProposalCardState();
}

class _QuestionProposalCardState extends State<QuestionProposalCard> {
  /// 按消息和提案编号记录勾选，编辑未勾选的题目时仍保留原选择。
  late Set<String> _selected;
  late Set<String> _known;
  bool _submitting = false;

  static String _keyOf(PendingQuestionProposal proposal) =>
      '${proposal.messageId}:${proposal.proposalId}';

  @override
  void initState() {
    super.initState();
    _known = {for (final proposal in widget.proposals) _keyOf(proposal)};
    _selected = Set<String>.of(_known);
  }

  @override
  void didUpdateWidget(covariant QuestionProposalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final keys = {for (final proposal in widget.proposals) _keyOf(proposal)};
    final added = keys.difference(_known);
    _selected = {..._selected.where(keys.contains), ...added};
    _known = keys;
  }

  void _toggle(PendingQuestionProposal proposal, bool value) {
    if (_submitting) return;
    final key = _keyOf(proposal);
    setState(() {
      if (value) {
        _selected.add(key);
      } else {
        _selected.remove(key);
      }
    });
  }

  Future<void> _submit({bool regroup = false}) async {
    if (_submitting) return;
    final picked = [
      for (final proposal in widget.proposals)
        if (_selected.contains(_keyOf(proposal))) proposal,
    ];
    if (picked.isEmpty) return;
    setState(() => _submitting = true);
    try {
      if (regroup) {
        await widget.onRegroup!(picked);
      } else {
        await widget.onAccept(picked);
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final proposals = widget.proposals;
    final count = proposals.length;
    final acceptedCount = widget.acceptedRows.length;
    final totalCount = acceptedCount + count;
    final single = count == 1;
    final fromPhoto =
        proposals.isNotEmpty &&
        proposals.every((proposal) => proposal.draft.imageHashes.isNotEmpty);
    final title = acceptedCount > 0
        ? '识别出 $totalCount 道题'
        : fromPhoto
        ? '从照片里识别出 $count 道题'
        : '识别出 $count 道题';
    final hint = acceptedCount > 0
        ? '已收入 $acceptedCount 道，余 $count 道待确认'
        : null;
    final picked = single
        ? 1
        : proposals
              .where((proposal) => _selected.contains(_keyOf(proposal)))
              .length;
    return ProposalCard(
      title: title,
      hint: hint,
      actions: [
        if (widget.onRegroup != null && picked > 0)
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: _submitting ? null : () => _submit(regroup: true),
            child: Text(picked == 1 ? '拆分题目' : '合并所选'),
          ),
        forui.FButton(
          variant: forui.FButtonVariant.primary,
          mainAxisSize: MainAxisSize.min,
          onPress: _submitting || picked == 0 ? null : _submit,
          prefix: _submitting
              ? const forui.FCircularProgress(
                  size: forui.FCircularProgressSizeVariant.sm,
                )
              : null,
          child: Text('收进题库'),
        ),
      ],
      children: [
        for (final accepted in widget.acceptedRows)
          _AcceptedAssetRow(asset: accepted, onOpen: widget.onOpenAccepted),
        if (widget.acceptedRows.isNotEmpty && proposals.isNotEmpty)
          const HairlineDivider(indent: 0, endIndent: 0),
        for (final (index, proposal) in proposals.indexed) ...[
          if (index > 0) const HairlineDivider(indent: 0, endIndent: 0),
          _ProposalQuestionRow(
            key: ValueKey('proposal-question-${_keyOf(proposal)}'),
            proposal: proposal,
            showCheckbox: !single,
            selected: single || _selected.contains(_keyOf(proposal)),
            enabled: !_submitting,
            onChanged: (value) => _toggle(proposal, value),
            imagePath: widget.imagePath,
            materialTitle: widget.materialTitles[proposal.draft.materialId],
            onRemoveImage: widget.onRemoveImage == null
                ? null
                : (hash) => widget.onRemoveImage!(proposal, hash),
            onEditStem: widget.onEditStem == null
                ? null
                : () => widget.onEditStem!(proposal),
            onDefer: widget.onDefer == null
                ? null
                : () => widget.onDefer!(proposal),
            onAppend: widget.onAppend == null
                ? null
                : () => widget.onAppend!(proposal),
          ),
        ],
        if (!single && picked < count)
          Padding(
            padding: EdgeInsets.only(top: theme.space.xs),
            child: Text(
              '已选 $picked 道',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

/// 多题部分收编时留在同一提案卡内的紧凑已收编行。
class _AcceptedAssetRow extends StatelessWidget {
  const _AcceptedAssetRow({required this.asset, this.onOpen});

  final AcceptedProposalAsset asset;
  final ValueChanged<Question>? onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final question = asset.question;
    final stem = (question?.displayTitle ?? asset.stem).trim();
    final row = Padding(
      padding: EdgeInsets.symmetric(vertical: theme.space.xs),
      child: Row(
        children: [
          Icon(
            question != null ? FLucideIcons.circleCheck : FLucideIcons.fileX,
            size: 14,
            color: question != null ? colors.primary : colors.onSurfaceVariant,
          ),
          SizedBox(width: theme.space.xs),
          Expanded(
            child: Text(
              stem.isEmpty ? '已收入题目' : stem,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.text.bodySmall.copyWith(
                color: question != null
                    ? colors.onSurface
                    : colors.onSurfaceVariant,
              ),
            ),
          ),
          SizedBox(width: theme.space.xs),
          if (question != null) ...[
            ZhixinMasteryTicks(
              mastery: question.mastery,
              compact: true,
              width: 6,
              height: 5,
              gap: 2,
            ),
            SizedBox(width: theme.space.tight),
            Text(
              '已收进题库',
              style: theme.text.caption.copyWith(color: colors.primary),
            ),
          ] else
            Text(
              '题目已删除',
              style: theme.text.caption.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
    if (question == null || onOpen == null) return row;
    return Semantics(
      button: true,
      label: '打开已收入题目：$stem',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onOpen!(question),
        child: PressFeedback.dim(child: row),
      ),
    );
  }
}

/// 提案卡里的一道题：多题带勾选框，单题隐藏勾选框并支持点题干直接编辑。
class _ProposalQuestionRow extends StatelessWidget {
  const _ProposalQuestionRow({
    super.key,
    required this.proposal,
    required this.showCheckbox,
    required this.selected,
    required this.enabled,
    required this.onChanged,
    this.imagePath,
    this.materialTitle,
    this.onRemoveImage,
    this.onEditStem,
    this.onDefer,
    this.onAppend,
  });

  final PendingQuestionProposal proposal;
  final bool showCheckbox;
  final bool selected;
  final bool enabled;
  final ValueChanged<bool> onChanged;
  final String Function(String hash)? imagePath;
  final String? materialTitle;
  final ValueChanged<String>? onRemoveImage;
  final VoidCallback? onEditStem;
  final VoidCallback? onDefer;
  final VoidCallback? onAppend;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final draft = proposal.draft;
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final title = materialTitle?.trim() ?? '';
    final source = [
      if (title.isNotEmpty && draft.pageNo != null)
        '《$title》第 ${draft.pageNo} 页'
      else if (title.isNotEmpty)
        '《$title》'
      else if (draft.pageNo != null)
        '第 ${draft.pageNo} 页',
      if (imagePath == null && draft.imageHashes.isNotEmpty)
        '含 ${draft.imageHashes.length} 张题图',
    ].join(' · ');
    final stem = draft.stem.trim().isEmpty ? '未命名题目' : draft.stem.trim();
    final hasMenu = onEditStem != null || onDefer != null || onAppend != null;
    final resolver = imagePath;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: theme.space.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showCheckbox) ...[
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: ZhixinCheckbox(
                value: selected,
                onChange: enabled ? onChanged : null,
                semanticsLabel: '选择题目：$stem',
              ),
            ),
            SizedBox(width: theme.space.sm),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: !enabled
                      ? null
                      : showCheckbox
                      ? () => onChanged(!selected)
                      : onEditStem,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: QuestionBody(
                              key: const ValueKey('question-proposal-stem'),
                              title: draft.title,
                              stem: stem,
                              compact: true,
                            ),
                          ),
                          if (!showCheckbox && onEditStem != null) ...[
                            SizedBox(width: theme.space.tight),
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Icon(
                                FLucideIcons.pencil,
                                size: 13,
                                color: theme.colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (source.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(source, style: muted),
                      ],
                      if (draft.suggestedTags.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          '标签：${draft.suggestedTags.join('、')}',
                          style: muted,
                        ),
                      ],
                    ],
                  ),
                ),
                if (resolver != null && draft.imageHashes.isNotEmpty) ...[
                  SizedBox(height: theme.space.xs),
                  Wrap(
                    spacing: theme.space.xs,
                    runSpacing: theme.space.xs,
                    children: [
                      for (final (index, hash) in draft.imageHashes.indexed)
                        _ProposalImageTile(
                          path: resolver(hash),
                          number: draft.imageHashes.length > 1
                              ? index + 1
                              : null,
                          onRemove: onRemoveImage == null || !enabled
                              ? null
                              : () => onRemoveImage!(hash),
                        ),
                    ],
                  ),
                ],
                if (draft.referenceSolution.isNotEmpty) ...[
                  SizedBox(height: theme.space.xs),
                  _FoldedReferenceSolution(text: draft.referenceSolution),
                ],
              ],
            ),
          ),
          // 改题干、追加到已有题目与暂缓都是逐题的低频操作，收进行尾一个更多
          // 菜单：原先每道题下面一排三枚按钮，识别出三道题就是九枚，盖过了
          // 卡片底部唯一的主按钮“收进题库”。
          if (hasMenu)
            Padding(
              key: const ValueKey('proposal-question-menu'),
              padding: const EdgeInsets.only(left: 2),
              child: moreMenu(
                label: '这道题的更多操作',
                items: [
                  if (onEditStem != null)
                    ZhixinMenuItem(
                      label: '改题干',
                      enabled: enabled,
                      onSelected: onEditStem,
                    ),
                  if (onAppend != null)
                    ZhixinMenuItem(
                      label: '追加到已有题目',
                      enabled: enabled,
                      onSelected: onAppend,
                    ),
                  if (onDefer != null)
                    ZhixinMenuItem(
                      label: '暂缓',
                      enabled: enabled,
                      onSelected: onDefer,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 提案行内的题图缩略图：点按预览大图，右上角可移除误挂的照片。
class _ProposalImageTile extends StatelessWidget {
  const _ProposalImageTile({
    required this.path,
    required this.number,
    this.onRemove,
  });

  final String path;
  final int? number;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final remove = onRemove;
    const width = 64.0;
    const height = 50.0;
    final suffix = number == null ? '' : ' $number';
    // 给移除按钮留出完整的 44 点点击区，避免超出 Stack 的部分看得到却点不到。
    final overhang = remove == null ? 0.0 : 20.0;
    return SizedBox(
      width: width + overhang,
      height: height + overhang,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            bottom: 0,
            child: Semantics(
              button: true,
              image: true,
              label: '查看题图$suffix',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => showImagePreview(context, path),
                child: PressFeedback.scale(
                  child: ImageThumbnail(
                    path: path,
                    width: width,
                    height: height,
                  ),
                ),
              ),
            ),
          ),
          if (remove != null)
            Positioned(
              top: 0,
              right: 0,
              child: ThumbnailRemoveButton(
                label: '移除题图$suffix',
                onPressed: remove,
              ),
            ),
        ],
      ),
    );
  }
}

/// 提案卡里的参考解法默认折叠，避免还没做题就被剧透。
class _FoldedReferenceSolution extends StatefulWidget {
  const _FoldedReferenceSolution({required this.text});

  final String text;

  @override
  State<_FoldedReferenceSolution> createState() =>
      _FoldedReferenceSolutionState();
}

class _FoldedReferenceSolutionState extends State<_FoldedReferenceSolution> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _open ? '收起参考解法' : '参考解法',
                    style: muted.copyWith(
                      color: theme.colors.primary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_open) ...[
          const SizedBox(height: 2),
          QuestionBody(
            key: const ValueKey('question-proposal-solution'),
            title: '',
            stem: widget.text,
            compact: true,
          ),
        ],
      ],
    );
  }
}

/// 拆分时由用户指定边界，合并时允许删去重复的公共条件。
class QuestionGroupingDialog extends StatefulWidget {
  const QuestionGroupingDialog({super.key, required this.selected});
  final List<PendingQuestionProposal> selected;
  @override
  State<QuestionGroupingDialog> createState() => _QuestionGroupingState();
}

class _QuestionGroupingState extends State<QuestionGroupingDialog> {
  late final _first = TextEditingController(
    text: widget.selected.map((p) => p.draft.stem).join('\n\n'),
  );
  final _second = TextEditingController();
  bool get _split => widget.selected.length == 1;
  String? _error;
  @override
  void dispose() {
    _first.dispose();
    _second.dispose();
    super.dispose();
  }

  void _save() {
    final parts = [_first.text.trim(), if (_split) _second.text.trim()];
    if (parts.any((s) => s.isEmpty)) {
      setState(() => _error = '请填写每道题的完整题干');
      return;
    }
    Navigator.of(context).pop(parts);
  }

  @override
  Widget build(BuildContext context) => ZhixinDialogLayout(
    title: Text(_split ? '拆分题目' : '合并所选'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _split
              ? '在两题之间点一下，再选择“从光标处拆分”。请为两题补全共用条件，分别核对配图。'
              : '请检查公共条件，删去重复的题干。合并后保留所选题目的配图和标签。',
        ),
        if (widget.selected.any((p) => p.draft.title.isNotEmpty))
          const Text('原题标题将清空，可在调整后重新填写。'),
        if (_split && widget.selected.first.draft.referenceSolution.isNotEmpty)
          const Text('原参考解法无法自动分配，拆分后不保留。'),
        const SizedBox(height: 12),
        forui.FTextField(
          suffixBuilder: voiceSuffix(_first),
          control: .managed(controller: _first),
          minLines: 3,
          maxLines: 8,
          label: Text(_split ? '第一题' : '合并后的题干'),
        ),
        if (_split) ...[
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            onPress: () {
              final at = _first.selection.start;
              if (at <= 0 || at >= _first.text.length) {
                setState(() => _error = '请将光标放在两道题之间');
                return;
              }
              _second.text = [
                _first.text.substring(at).trim(),
                _second.text,
              ].where((s) => s.isNotEmpty).join('\n');
              _first.text = _first.text.substring(0, at).trim();
              setState(() => _error = null);
            },
            child: const Text('从光标处拆分'),
          ),
          forui.FTextField(
            suffixBuilder: voiceSuffix(_second),
            control: .managed(controller: _second),
            minLines: 2,
            maxLines: 6,
            label: const Text('第二题'),
          ),
        ],
        if (_error != null) Text(_error!),
      ],
    ),
    actions: [
      cancelZhixinButton(context),
      confirmZhixinButton(context, label: '确认划分', onPress: _save),
    ],
  );
}

/// 控制器由对话框自己持有：`showZhixinDialog` 返回时退场动画还没有走完，调用方
/// 在那时 dispose 会让退场中的输入框继续使用已释放的控制器。
class QuestionStemEditorDialog extends StatefulWidget {
  const QuestionStemEditorDialog({
    super.key,
    required this.proposal,
    required this.onSave,
  });
  final PendingQuestionProposal proposal;
  final Future<void> Function(
    PendingQuestionProposal,
    String title,
    String stem,
  )
  onSave;

  @override
  State<QuestionStemEditorDialog> createState() =>
      _QuestionStemEditorDialogState();
}

class _QuestionStemEditorDialogState extends State<QuestionStemEditorDialog> {
  late var _proposal = widget.proposal;
  late final _title = TextEditingController(text: _proposal.draft.title);
  late final _controller = TextEditingController(text: _proposal.draft.stem);
  bool _saving = false;
  String? _failure;

  @override
  void dispose() {
    _title.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final title = _title.text.trim();
    final stem = _controller.text.trim();
    if (stem.isEmpty) {
      setState(() => _failure = '题干不能为空');
      return;
    }
    if (title == _proposal.draft.title && stem == _proposal.draft.stem) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.onSave(_proposal, title, stem);
      if (mounted) Navigator.of(context).pop(true);
    } on QuestionProposalConflict catch (error) {
      if (!mounted) return;
      final latest = error.current.draft;
      setState(() {
        if (title == _proposal.draft.title) _title.text = latest.title;
        if (stem == _proposal.draft.stem) _controller.text = latest.stem;
        _proposal = error.current;
        _saving = false;
        _failure = null;
      });
    } catch (error, stack) {
      if (!mounted) return;
      final notice = error is UserFailure
          ? error.message
          : describeFailure(
              context,
              error,
              stack,
              action: '保存题干',
              kind: 'discussion_rename_question',
              next: retryNext,
            );
      setState(() {
        _failure = notice;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final conflict = _proposal != widget.proposal;
    return PopScope<bool>(
      canPop: !_saving,
      child: ZhixinDialogLayout(
        title: const Text('修改题干'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (conflict) ...[
              const Text('这道题已在别处修改。请核对最新内容，确认后保存输入框中的文字。'),
              Text(
                '最新标题：${_proposal.draft.title.isEmpty ? '未填写' : _proposal.draft.title}',
              ),
              Text('最新题干：${_proposal.draft.stem}'),
              const SizedBox(height: 12),
            ],
            forui.FTextField(
              enabled: !_saving,
              control: .managed(controller: _title),
              label: const Text('题目标题（可选）'),
            ),
            const SizedBox(height: 12),
            forui.FTextField(
              enabled: !_saving,
              suffixBuilder: voiceSuffix(_controller, enabled: !_saving),
              key: const ValueKey('proposal-stem-field'),
              control: .managed(controller: _controller),
              minLines: 2,
              maxLines: 6,
              label: const Text('题干'),
              hint: '收入题库时按新题干保存',
            ),
            if (_failure != null)
              Text(
                _failure!,
                style: TextStyle(color: context.zhixin.colors.error),
              ),
          ],
        ),
        actions: [
          cancelZhixinButton(context, enabled: !_saving),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: _saving ? null : _submit,
            child: Text(conflict ? '确认修改' : '保存'),
          ),
        ],
      ),
    );
  }
}

/// 一条事实回执：左边一行灰字说明写入了什么，右边按回执状态决定动作。
///
/// 有效回执显示主色“撤销”，已主动撤销标明“已撤销”，超过保留期或已清理时只保留
/// 事实文字并隐藏撤销入口。
class ReceiptStrip extends StatelessWidget {
  const ReceiptStrip({
    super.key,
    required this.text,
    this.onUndo,
    this.margin,
    this.state = ReceiptState.active,
  });

  final String text;
  final VoidCallback? onUndo;
  final EdgeInsetsGeometry? margin;
  final ReceiptState state;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final enabled = onUndo != null && state == ReceiptState.active;
    return Padding(
      padding: margin ?? discussionCardMargin(theme),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: theme.text.caption.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
          if (state == ReceiptState.reverted) ...[
            SizedBox(width: theme.space.xs),
            Text(
              '已撤销',
              key: const ValueKey('receipt-strip-reverted'),
              style: theme.text.caption.copyWith(
                color: colors.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            ),
          ] else if (state == ReceiptState.active) ...[
            SizedBox(width: theme.space.xs),
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              size: forui.FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: onUndo,
              child: Text(
                '撤销',
                style: theme.text.labelLarge.copyWith(
                  color: enabled
                      ? colors.primary
                      : colors.onSurfaceVariant.withValues(alpha: 0.45),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 本次回答实际写入的改动，每条一行回执；有效期内可以单独撤销。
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final change in changes)
          ReceiptStrip(
            text: change.text,
            state: change.receiptState,
            onUndo: change.canUndo ? () => onUndo(change) : null,
          ),
      ],
    );
  }
}

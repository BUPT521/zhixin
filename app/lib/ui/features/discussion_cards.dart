import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../design/zhixin_checkbox.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_menu.dart';
import '../design/zhixin_ticks.dart';

import '../../application/buddy_actions.dart';
import '../../application/discussion_service.dart';
import '../../application/memory_view.dart';
import '../../domain/models/buddy_protocol.dart';
import '../../domain/models/memory.dart' show MemorySourceKind;
import '../../domain/models/question.dart' show QuestionMastery;
import 'discussion_message.dart' show discussionCardRadius;
import '../shared/image_preview.dart';
import '../shared/workspace_widgets.dart';

/// 讨论里各类卡片共用的外边距：与消息列同宽，左右对齐页面边距。
///
/// 卡片彼此靠留白分开，不再各自造一套外框：所有卡片用 [discussionCardRadius]
/// 的圆角、一像素边线、同样的内边距与底部右侧对齐的按钮。
EdgeInsets discussionCardMargin(ZhixinTheme theme) =>
    EdgeInsets.fromLTRB(theme.space.page, 12, theme.space.page, 0);

/// 卡片外壳：实色表面、统一圆角与边线，不叠玻璃、不画阴影。
class _CardSurface extends StatelessWidget {
  const _CardSurface({required this.child, this.margin});

  final Widget child;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: margin ?? discussionCardMargin(theme),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: theme.colors.card,
          shape: RoundedSuperellipseBorder(
            borderRadius: discussionCardRadius,
            side: BorderSide(color: theme.colors.outlineVariant, width: 1),
          ),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(theme.space.md, 14, theme.space.md, 14),
          child: child,
        ),
      ),
    );
  }
}

/// 提案卡的共用外壳：记忆建议、下一步建议与题目提取共用这一种外观。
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
    final headerStyle = theme.text.bodySmall.copyWith(
      fontSize: 13,
      color: colors.onSurfaceVariant,
    );
    return _CardSurface(
      margin: margin,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  title,
                  style: headerStyle.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              if (hint != null) ...[
                SizedBox(width: theme.space.sm),
                Flexible(
                  child: Text(
                    hint!,
                    textAlign: TextAlign.end,
                    style: headerStyle,
                  ),
                ),
              ],
            ],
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
/// “按这段提问作答”的入口承接原先顶栏的开始作答，点按后才把提问收进题库。
class QuestionCard extends StatelessWidget {
  const QuestionCard({
    super.key,
    required this.stem,
    required this.mastery,
    required this.onAnswer,
    this.onLink,
    this.onCreateItem,
    this.imagePaths = const [],
    this.answerLabel = '去作答',
    this.margin,
  });

  final String stem;
  final QuestionMastery mastery;
  final VoidCallback onAnswer;

  /// 关联到已有学习事项；没有题目编号的占位卡不提供。
  final VoidCallback? onLink;

  /// 以这道题新建一条学习事项。
  final VoidCallback? onCreateItem;

  /// 题图在本机的路径；有图时在题干右侧显示缩略图，多张图标出余量。
  final List<String> imagePaths;

  final String answerLabel;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final label = mastery == QuestionMastery.unknown
        ? QuestionMastery.unmastered.label
        : mastery.label;
    final hasMenu = onLink != null || onCreateItem != null;
    return _CardSurface(
      margin: margin,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                '题目',
                style: theme.text.bodySmall.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: colors.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              ZhixinMasteryTicks(
                mastery: mastery,
                compact: true,
                width: 8,
                height: 6,
                gap: 3,
              ),
              SizedBox(width: theme.space.tight),
              Text(
                label,
                style: theme.text.bodySmall.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
          SizedBox(height: theme.space.xs),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  stem,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: theme.text.bodyMedium.copyWith(
                    fontSize: 16,
                    height: 1.55,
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
                      label: '关联已有事项',
                      enabled: onLink != null,
                      onSelected: onLink,
                    ),
                    ZhixinMenuItem(
                      label: '新建学习事项',
                      enabled: onCreateItem != null,
                      onSelected: onCreateItem,
                    ),
                  ],
                ),
            ],
          ),
        ],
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
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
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
                        borderRadius: BorderRadius.circular(6),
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
    if (!pending) {
      final receipt = switch (action) {
        MemoryCardAction.add => '已记下：${draft.content}',
        MemoryCardAction.update => '已修改记忆：${draft.content}',
        MemoryCardAction.delete =>
          '已删除记忆：${draft.previousContent ?? draft.content}',
      };
      return ReceiptStrip(
        text: receipt,
        onUndo: item.receiptId == null ? null : onUndo,
      );
    }
    // 来源用领域标签：卡片与记忆页对同一条记忆说同一个词。
    final source =
        (draft.source == MemorySource.user
                ? MemorySourceKind.user
                : MemorySourceKind.conversation)
            .label;
    final valid = draft.validLabel;
    final title = switch (action) {
      MemoryCardAction.add => '建议记住',
      MemoryCardAction.update => '建议修改记忆',
      MemoryCardAction.delete => '建议删除记忆',
    };
    final acceptLabel = switch (action) {
      MemoryCardAction.add => '记下',
      MemoryCardAction.update => '保存修改',
      MemoryCardAction.delete => '删除',
    };
    final dismissLabel = switch (action) {
      MemoryCardAction.add => '不记',
      MemoryCardAction.update => '不改',
      MemoryCardAction.delete => '保留',
    };
    return ProposalCard(
      title: title,
      hint: '待确认',
      actions: [
        forui.FButton(
          variant: action == MemoryCardAction.delete
              ? forui.FButtonVariant.destructive
              : forui.FButtonVariant.primary,
          mainAxisSize: MainAxisSize.min,
          onPress: onAccept,
          child: Text(acceptLabel),
        ),
        forui.FButton(
          variant: forui.FButtonVariant.ghost,
          mainAxisSize: MainAxisSize.min,
          onPress: onDismiss,
          child: Text(dismissLabel),
        ),
      ],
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
        if (draft.tooLong) ...[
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
      ],
    );
  }
}

/// 一条还没有接受的下一步建议；与记忆建议、题目提取共用提案卡外观。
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
    return ProposalCard(
      title: '下一步建议',
      hint: minutes != null && minutes > 0 ? '约 $minutes 分钟' : null,
      actions: [
        forui.FButton(
          variant: forui.FButtonVariant.primary,
          mainAxisSize: MainAxisSize.min,
          onPress: onAccept,
          child: const Text('保存为学习事项'),
        ),
        forui.FButton(
          variant: forui.FButtonVariant.secondary,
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
      ],
    );
  }
}

/// 一条还没有收入题库的题目提案：题干、出处与建议标签一起给用户确认。
///
/// 同一条回答里识别出的题目合在一张提案卡里，标题写识别出的题数，逐题勾选，
/// 一次“收进题库”只收被勾选的那些。每道题可单独“改题干”“暂缓”或“追加到已有题目”，写入仍由
/// 讨论页逐条走 [DiscussionCardActions.acceptQuestionProposal]，收入之后提案在
/// 记录里标记已接受，暂缓的记下暂缓，卡片随之收起，改动回执单独列出。
class QuestionProposalCard extends StatefulWidget {
  const QuestionProposalCard({
    super.key,
    required this.proposals,
    required this.onAccept,
    this.onEditStem,
    this.onDefer,
    this.onAppend,
  });

  final List<PendingQuestionProposal> proposals;

  /// 提交被勾选的题目；返回的 Future 完成前按钮保持等待，连点只提交一次。
  final Future<void> Function(List<PendingQuestionProposal> proposals) onAccept;

  /// 改某一题提案的题干；为空时不显示入口。
  final ValueChanged<PendingQuestionProposal>? onEditStem;

  /// 暂缓某一题提案；为空时不显示入口。
  final ValueChanged<PendingQuestionProposal>? onDefer;

  /// 把某一题提案追加到已有题目（只新增本次作答）；为空时不显示入口。
  final ValueChanged<PendingQuestionProposal>? onAppend;

  @override
  State<QuestionProposalCard> createState() => _QuestionProposalCardState();
}

class _QuestionProposalCardState extends State<QuestionProposalCard> {
  /// 勾选状态按提案身份记录：记录重读或列表重建时，已勾掉的那一题不会被悄悄
  /// 重新勾上。
  late Set<String> _selected;
  late Set<String> _known;
  bool _submitting = false;

  static String _keyOf(PendingQuestionProposal proposal) =>
      '${proposal.messageId}:${proposal.proposalId}:${proposal.draft.contentId}';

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

  Future<void> _submit() async {
    if (_submitting) return;
    final picked = [
      for (final proposal in widget.proposals)
        if (_selected.contains(_keyOf(proposal))) proposal,
    ];
    if (picked.isEmpty) return;
    setState(() => _submitting = true);
    try {
      await widget.onAccept(picked);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final proposals = widget.proposals;
    final count = proposals.length;
    final fromPhoto = proposals.any(
      (proposal) => proposal.draft.imageHashes.isNotEmpty,
    );
    final title = fromPhoto ? '从照片里识别出 $count 道题' : '识别出 $count 道题';
    final picked = proposals
        .where((proposal) => _selected.contains(_keyOf(proposal)))
        .length;
    return ProposalCard(
      title: title,
      hint: '勾选后收进题库',
      actions: [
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
        for (final (index, proposal) in proposals.indexed) ...[
          if (index > 0) const HairlineDivider(indent: 0, endIndent: 0),
          _ProposalQuestionRow(
            key: ValueKey('proposal-question-${_keyOf(proposal)}'),
            proposal: proposal,
            selected: _selected.contains(_keyOf(proposal)),
            enabled: !_submitting,
            onChanged: (value) => _toggle(proposal, value),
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
        if (picked < count)
          Padding(
            padding: EdgeInsets.only(top: theme.space.xs),
            child: Text(
              '已勾选 $picked 道，未勾选的不会收入。',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

/// 提案卡里的一道题：勾选框与题干、页码、题图、知识点与参考解法。
class _ProposalQuestionRow extends StatelessWidget {
  const _ProposalQuestionRow({
    super.key,
    required this.proposal,
    required this.selected,
    required this.enabled,
    required this.onChanged,
    this.onEditStem,
    this.onDefer,
    this.onAppend,
  });

  final PendingQuestionProposal proposal;
  final bool selected;
  final bool enabled;
  final ValueChanged<bool> onChanged;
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
    final origin = [
      if (draft.pageNo != null) '第 ${draft.pageNo} 页',
      if (draft.imageHashes.isNotEmpty) '含 ${draft.imageHashes.length} 张题图',
    ].join(' · ');
    final stem = draft.stem.trim().isEmpty ? '未命名题目' : draft.stem.trim();
    return Padding(
      padding: EdgeInsets.symmetric(vertical: theme.space.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: ZhixinCheckbox(
              value: selected,
              onChange: enabled ? onChanged : null,
              semanticsLabel: '选择题目：$stem',
            ),
          ),
          SizedBox(width: theme.space.sm),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: enabled ? () => onChanged(!selected) : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    stem,
                    key: const ValueKey('question-proposal-stem'),
                    style: theme.text.bodyMedium.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colors.onSurface,
                    ),
                  ),
                  if (origin.isNotEmpty) ...[
                    SizedBox(height: 2),
                    Text(
                      // 材料名称由讨论页另行显示；这里只说明这道题在第几页、带几张图。
                      origin,
                      style: muted,
                    ),
                  ],
                  if (draft.suggestedTags.isNotEmpty) ...[
                    SizedBox(height: 2),
                    Text('知识点：${draft.suggestedTags.join('、')}', style: muted),
                  ],
                  if (draft.referenceSolution.isNotEmpty) ...[
                    SizedBox(height: 2),
                    Text(
                      '参考解法：${draft.referenceSolution}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: muted,
                    ),
                  ],
                  if (onEditStem != null ||
                      onDefer != null ||
                      onAppend != null) ...[
                    SizedBox(height: theme.space.tight),
                    Wrap(
                      spacing: theme.space.xs,
                      runSpacing: theme.space.xs,
                      children: [
                        if (onEditStem != null)
                          forui.FButton(
                            variant: forui.FButtonVariant.ghost,
                            size: forui.FButtonSizeVariant.sm,
                            mainAxisSize: MainAxisSize.min,
                            onPress: enabled ? onEditStem : null,
                            child: const Text('改题干'),
                          ),
                        if (onAppend != null)
                          forui.FButton(
                            key: const ValueKey('proposal-append-existing'),
                            variant: forui.FButtonVariant.ghost,
                            size: forui.FButtonSizeVariant.sm,
                            mainAxisSize: MainAxisSize.min,
                            onPress: enabled ? onAppend : null,
                            child: const Text('追加到已有题目'),
                          ),
                        if (onDefer != null)
                          forui.FButton(
                            variant: forui.FButtonVariant.ghost,
                            size: forui.FButtonSizeVariant.sm,
                            mainAxisSize: MainAxisSize.min,
                            onPress: enabled ? onDefer : null,
                            child: const Text('暂缓'),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 修改一条题目提案的题干；确定之后由调用方写回消息载荷，收入题库时按新题干保存。
///
/// 控制器由对话框自己持有：`showZhixinDialog` 返回时退场动画还没有走完，调用方
/// 在那时 dispose 会让退场中的输入框继续使用已释放的控制器。
class QuestionStemEditorDialog extends StatefulWidget {
  const QuestionStemEditorDialog({super.key, required this.initialStem});

  final String initialStem;

  @override
  State<QuestionStemEditorDialog> createState() =>
      _QuestionStemEditorDialogState();
}

class _QuestionStemEditorDialogState extends State<QuestionStemEditorDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialStem);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final stem = _controller.text.trim();
    if (stem.isEmpty) return;
    Navigator.of(context).pop(stem);
  }

  @override
  Widget build(BuildContext context) {
    return ZhixinDialogLayout(
      title: const Text('修改题干'),
      content: forui.FTextField(
        key: const ValueKey('proposal-stem-field'),
        control: .managed(controller: _controller),
        minLines: 2,
        maxLines: 6,
        label: const Text('题干'),
        hint: '收入题库时按这里改好的题干保存，原题图与参考解法不变',
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _submit),
      ],
    );
  }
}

/// 一条回执：左边一行灰字说明写入了什么，右边主色文字“撤销”。
///
/// 撤销仍由页面调用现有用例与 `action_receipt`，这里只负责展示与转发；没有
/// 回执编号时按钮不可点。
class ReceiptStrip extends StatelessWidget {
  const ReceiptStrip({super.key, required this.text, this.onUndo, this.margin});

  final String text;
  final VoidCallback? onUndo;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final enabled = onUndo != null;
    return Padding(
      padding: margin ?? discussionCardMargin(theme),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: theme.text.bodySmall.copyWith(
                fontSize: 13,
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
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
      ),
    );
  }
}

/// 本次回答实际写入的改动，每条一行回执，可以单独撤销。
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
          ReceiptStrip(text: change.text, onUndo: () => onUndo(change)),
      ],
    );
  }
}

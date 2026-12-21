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
import '../../domain/models/chat_message_payload.dart' show ChatProposal;
import '../../domain/models/memory_draft.dart';
import '../../domain/models/question.dart' show QuestionMastery;
import '../shared/image_preview.dart';
import '../shared/workspace_widgets.dart';

/// 讨论里各类卡片共用的外边距：与消息列同宽，左右对齐页面边距。
///
/// 卡片彼此靠留白分开，不再各自造一套外框：所有卡片用 [ZhixinRadius.card]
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
            borderRadius: theme.radius.card,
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
    this.onCreateItem,
    this.imagePaths = const [],
    this.answerLabel = '去作答',
    this.margin,
    this.stemMaxLines = 4,
  });

  final String stem;

  /// 题目的掌握度；为空表示这还只是一段提问、没有收进题库（占位卡），右上角
  /// 写“未收入题库”，不画掌握度四格——还没收的题谈不上“未掌握”。
  final QuestionMastery? mastery;

  /// 题干最多显示几行。占位卡的题干就是正上方用户自己发的那条消息，只留两行
  /// 让人认出是哪一段，不再把同一段话整段重复一遍。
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
    final mastery = this.mastery;
    final label = mastery == null
        ? '未收入题库'
        : mastery == QuestionMastery.unknown
        ? QuestionMastery.unmastered.label
        : mastery.label;
    final hasMenu = onCreateItem != null;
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
                style: theme.text.caption.copyWith(
                  fontWeight: FontWeight.w500,
                  color: colors.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              if (mastery != null) ...[
                ZhixinMasteryTicks(
                  mastery: mastery,
                  compact: true,
                  width: 8,
                  height: 6,
                  gap: 3,
                ),
                SizedBox(width: theme.space.tight),
              ],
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
          borderRadius: theme.radius.block,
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
    final source = draft.source == MemorySource.user ? '你说的' : '对话中整理';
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
    'operation': '已执行写入',
    'tag': '建议标签',
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final knownKind = proposal.kindKnown;
    final knownStatus = proposal.statusKnown;
    final summary = proposal.summary;
    return ProposalCard(
      title: knownKind ? (_kindLabels[proposal.kind] ?? '提案') : '需要新版本处理',
      hint: knownStatus ? '只读' : '已处理',
      children: [
        if (summary.isNotEmpty) ...[
          Text(summary, style: theme.text.bodyMedium),
          SizedBox(height: theme.space.xs),
        ],
        Text(
          knownKind ? '这条提案的状态无法识别，按已处理只读展示。' : '这条提案需要新版本处理，当前版本只读展示。',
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

/// 讨论页里的建议标签提案：只读兜底，采用与忽略只在题目页的批改卡片里做。
///
/// 批改给出的建议标签由题目页处理；从讨论页打开含批改消息的求助线程时，这里
/// 只显示建议内容与处理入口说明，不提供采用、忽略按钮，也不写库。
class TagProposalCard extends StatelessWidget {
  const TagProposalCard({super.key, required this.proposal});

  final ChatProposal proposal;

  static const Map<String, String> _hints = {
    'pending': '待处理',
    'accepted': '已采用',
    'dismissed': '已忽略',
  };

  static const Map<String, String> _notes = {
    'pending': '在题目页确认',
    'accepted': '已在题目页采用',
    'dismissed': '已在题目页忽略',
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final names = tagProposalNames(proposal);
    final known = proposal.statusKnown;
    return ProposalCard(
      title: '建议标签',
      hint: known ? _hints[proposal.status] : '只读',
      children: [
        Text(
          '建议标签：${names.join('、')}',
          key: const ValueKey('tag-proposal-names'),
          style: theme.text.bodyMedium,
        ),
        SizedBox(height: theme.space.xs),
        Text(
          known ? _notes[proposal.status]! : '这条建议标签的状态无法识别，按只读展示。',
          key: const ValueKey('tag-proposal-note'),
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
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

/// 提案卡里的一道题：勾选框与题干、页码、题图、标签与参考解法。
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
    final hasMenu = onEditStem != null || onDefer != null || onAppend != null;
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
                    Text('标签：${draft.suggestedTags.join('、')}', style: muted),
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
                ],
              ),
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
              style: theme.text.caption.copyWith(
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

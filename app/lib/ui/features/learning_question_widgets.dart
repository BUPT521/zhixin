/// 题目页的展示部件：题卡、草稿与符号栏、提示卡、订正视图与编辑对话框。
///
/// 页面只负责取数、保存、请求与状态切换；这里不读写数据，所有颜色、字号与圆角
/// 都从 `context.zhixin` 取，深浅色、主题色与大字号因此共用同一份口径。
library;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/learning_service.dart' show SuggestedTagProposal;
import '../../application/similar_questions.dart';
import '../../domain/models/question.dart';
import '../../domain/models/study.dart' show Tag;
import '../../domain/rules/time_format.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_ticks.dart';
import '../shared/image_preview.dart';
import '../shared/markdown_text.dart';
import '../shared/question_body.dart';
import '../shared/streaming_reply.dart';
import '../shared/workspace_widgets.dart';
import 'learning_question_parts.dart';
import 'source_panes.dart';
import 'navigation.dart';

/// 页面里的按钮：高度与全应用按钮相同，文字单行不换行，窄屏由布局决定是否换行。
forui.FButton quizButton({
  Key? key,
  required String label,
  required VoidCallback? onPress,
  forui.FButtonVariant variant = forui.FButtonVariant.primary,
  Widget? prefix,
  bool expand = false,
}) => forui.FButton(
  key: key,
  variant: variant,
  mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
  onPress: onPress,
  prefix: prefix,
  // FButton 的内容是一个 Row；给展开宽度时文字必须可收缩，否则窄屏上
  // Row 会按文字的固有宽度溢出，而不是把标签省略。
  child: expand
      ? Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
        )
      : Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
);

TextStyle _noteStyle(ZhixinTheme theme) =>
    theme.text.caption.copyWith(color: theme.colors.onSurfaceVariant);

/// 可展开的一段：标题一行，点按展开或收起内容。
class QuizFold extends StatefulWidget {
  const QuizFold({
    super.key,
    required this.title,
    this.trailing,
    required this.child,
    this.initiallyOpen = false,
    this.enabled = true,
  });

  final String title;
  final String? trailing;
  final Widget child;
  final bool initiallyOpen;
  final bool enabled;

  @override
  State<QuizFold> createState() => _QuizFoldState();
}

class _QuizFoldState extends State<QuizFold> {
  late bool _open = widget.initiallyOpen;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final trailing = widget.trailing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: widget.enabled,
          label: trailing == null ? widget.title : '${widget.title} $trailing',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.enabled ? () => setState(() => _open = !_open) : null,
            child: PressFeedback.dim(
              enabled: widget.enabled,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(widget.title, style: theme.text.sectionTitle),
                    ),
                    if (trailing != null) ...[
                      Text(trailing, style: _noteStyle(theme)),
                      const SizedBox(width: 8),
                    ],
                    Icon(
                      _open ? FLucideIcons.chevronUp : FLucideIcons.chevronDown,
                      size: 16,
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        ExpandReveal(
          visible: _open,
          child: Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: widget.child,
          ),
        ),
      ],
    );
  }
}

/// 题卡：题干、题图缩略图、标签、掌握度四格与文字、来源与只读相似题。
///
/// 订正视图通过 [showReference] 等开关复用同一张题卡，参考解法统一放在订正
/// 内容里折叠。
class QuizQuestionCard extends StatelessWidget {
  const QuizQuestionCard({
    super.key,
    required this.question,
    this.imagePaths = const [],
    this.originConversationId,
    this.originTitle,
    this.originDeleted = false,
    this.helpThreadId,
    this.onOpenHelpThread,
    this.lastAttempt,
    this.showReference = false,
    this.showOrigin = true,
    this.showLastAttempt = true,
    this.similar = const [],
    this.onOpenDiscussion,
    this.onEditTags,
    this.onRemoveTag,
    this.suggestedTagProposals = const [],
    this.onAcceptSuggestedTags,
    this.onDismissSuggestedTags,
    this.tagActionsEnabled = true,
  });

  final Question question;
  final List<String> imagePaths;
  final String? originConversationId;
  final String? originTitle;

  /// 题目记着来源链接，但来源讨论已经被删除；入口改成只读的“来源已删除”。
  final bool originDeleted;

  /// 最近一次作答的求助线程；为空表示还没有发起过提示、讲解或批改。
  final String? helpThreadId;
  final VoidCallback? onOpenHelpThread;
  final Attempt? lastAttempt;
  final bool showReference;
  final bool showOrigin;
  final bool showLastAttempt;
  final List<SimilarQuestion> similar;
  final VoidCallback? onOpenDiscussion;

  /// 题卡标签区的“+ 标签”入口；为空时不显示。
  final VoidCallback? onEditTags;

  /// 移除单个标签；为空时标签只显示不可移除。
  final ValueChanged<Tag>? onRemoveTag;

  /// 批改给出的建议标签提案；待确认项紧贴标签栏呈现为可点的浅色胶囊。
  final List<SuggestedTagProposal> suggestedTagProposals;
  final ValueChanged<SuggestedTagProposal>? onAcceptSuggestedTags;
  final ValueChanged<SuggestedTagProposal>? onDismissSuggestedTags;
  final bool tagActionsEnabled;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final stem = question.displayStem;
    final body = QuestionBody(title: question.title, stem: stem);
    final reference = question.referenceSolution.trim();
    final origin = originConversationId;
    final attempt = lastAttempt;
    return Container(
      key: const ValueKey('learning-question-card'),
      decoration: theme.cardDecoration,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (imagePaths.isEmpty)
            body
          else
            LayoutBuilder(
              builder: (context, box) {
                const thumbnail = 76.0;
                const gap = 12.0;
                final em = MediaQuery.textScalerOf(context)
                    .scale(theme.text.questionStem.fontSize ?? 16);
                // 侧排时给题干留出至少十个汉字的行宽。
                final inline =
                    box.maxWidth - thumbnail - gap >= 10 * em &&
                    !stem.contains(RegExp(r'[\r\n]')) &&
                    stem.length <= 60;
                final below = imagePaths.skip(inline ? 1 : 0);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (inline)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: body),
                          const SizedBox(width: gap),
                          _QuestionImage(
                            path: imagePaths.first,
                            width: thumbnail,
                            height: thumbnail,
                          ),
                        ],
                      )
                    else
                      body,
                    if (below.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final path in below)
                            _QuestionImage(path: path, width: 104, height: 88),
                        ],
                      ),
                    ],
                  ],
                );
              },
            ),
          if (question.pageNo != null) ...[
            const SizedBox(height: 8),
            quizButton(
              label: '关联材料第 ${question.pageNo} 页',
              variant: forui.FButtonVariant.ghost,
              onPress: question.materialId == null
                  ? null
                  : () {
                      final id = question.materialId!;
                      final n = question.pageNo!;
                      if (context
                              .findAncestorStateOfType<SourcePanesState>()
                              ?.locate(id, n) !=
                          true) {
                        openMaterial(context, id, pageNo: n);
                      }
                    },
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final tag in question.tags)
                _TagChip(
                  label: tag.title,
                  onRemove: onRemoveTag == null
                      ? null
                      : () => onRemoveTag!(tag),
                ),
              for (final proposal in suggestedTagProposals)
                if (proposal.pending)
                  if (proposal.tags
                          .where(
                            (tag) => !question.tags.any((t) => t.title == tag),
                          )
                          .toList(growable: false)
                      case final visibleTags when visibleTags.isNotEmpty) ...[
                    for (final tag in visibleTags)
                      _SuggestedTagCapsule(
                        label: tag,
                        enabled:
                            tagActionsEnabled && onAcceptSuggestedTags != null,
                        onTap: onAcceptSuggestedTags == null
                            ? null
                            : () => onAcceptSuggestedTags!(proposal),
                      ),
                    if (onDismissSuggestedTags != null)
                      Semantics(
                        button: true,
                        label: '忽略建议标签',
                        child: GestureDetector(
                          key: const ValueKey('learning-tag-proposal-dismiss'),
                          behavior: HitTestBehavior.opaque,
                          onTap: tagActionsEnabled
                              ? () => onDismissSuggestedTags!(proposal)
                              : null,
                          child: PressFeedback.dim(
                            enabled: tagActionsEnabled,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 5,
                              ),
                              child: Text(
                                '忽略',
                                style: theme.text.labelSmall.copyWith(
                                  color: theme.colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
              if (question.tags.isEmpty &&
                  !suggestedTagProposals.any(
                    (p) =>
                        p.pending &&
                        p.tags.any(
                          (tag) => !question.tags.any((t) => t.title == tag),
                        ),
                  ))
                Text('未加标签', style: _noteStyle(theme)),
              if (onEditTags != null)
                GestureDetector(
                  key: const ValueKey('learning-add-tag'),
                  behavior: HitTestBehavior.opaque,
                  onTap: onEditTags,
                  child: PressFeedback.dim(
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 48),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            FLucideIcons.plus,
                            size: 14,
                            color: theme.colors.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '标签',
                            style: theme.text.labelMedium.copyWith(
                              color: theme.colors.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              ZhixinMasteryTicks(mastery: question.mastery),
              Text(
                masteryLabel(question.mastery),
                style: theme.text.labelLarge.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (question.nextReviewAt case final due?)
                Text('${monthDay(due)}复习', style: _noteStyle(theme)),
            ],
          ),
          if (showLastAttempt && attempt != null && attempt.submitted) ...[
            const SizedBox(height: 8),
            Text(
              '上次作答：${attemptSummary(attempt)}'
              '${attempt.submittedAt == null ? '' : ' · ${monthDay(attempt.submittedAt!)}'}',
              style: _noteStyle(theme),
            ),
          ],
          if (showOrigin && origin != null)
            _CardLink(
              key: const ValueKey('learning-origin-link'),
              icon: FLucideIcons.messageCircle,
              label: '来自讨论：${_originLabel(originTitle)}',
              onTap: onOpenDiscussion,
            )
          else if (showOrigin && originDeleted)
            _CardLink(
              key: const ValueKey('learning-origin-deleted'),
              icon: FLucideIcons.messageCircleOff,
              label: '来源已删除',
              onTap: null,
            ),
          if (helpThreadId != null)
            _CardLink(
              key: const ValueKey('learning-help-thread'),
              icon: FLucideIcons.messagesSquare,
              label: '求助记录',
              onTap: onOpenHelpThread,
            ),
          if (showReference && reference.isNotEmpty) ...[
            const SizedBox(height: 8),
            QuizFold(
              title: '参考解法',
              child: MarkdownText(reference, large: false),
            ),
          ],
          if (similar.isNotEmpty) ...[
            const SizedBox(height: 4),
            QuizFold(
              title: '相似题',
              trailing: '${similar.length} 道',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final item in similar) _SimilarQuestionRow(item: item),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _originLabel(String? title) {
    final clean = title?.trim() ?? '';
    return clean.isEmpty ? '原讨论' : clean;
  }
}

/// 题卡下方的一行入口；[onTap] 为空时只显示说明（来源已删除等）。
class _CardLink extends StatelessWidget {
  const _CardLink({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final enabled = onTap != null;
    final color = enabled
        ? theme.colors.primary
        : theme.colors.onSurfaceVariant;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.text.bodyMedium.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
    if (!enabled) return row;
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: PressFeedback.dim(child: row),
      ),
    );
  }
}

/// 一条只读相似题：题干首行、关联原因与四档掌握度；点按不打开、不改动原题。
class _SimilarQuestionRow extends StatelessWidget {
  const _SimilarQuestionRow({required this.item});

  final SimilarQuestion item;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final question = item.question;
    return Container(
      key: ValueKey('learning-similar-${question.id}'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: ShapeDecoration(
        // 题卡里再套的一块面：取控件面，与外层卡片同色时看不出一条的边界。
        color: theme.colors.surfaceContainerHigh,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question.displayTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.text.bodyMedium.copyWith(height: 1.5),
          ),
          const SizedBox(height: 4),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(item.reason, style: _noteStyle(theme)),
              ZhixinMasteryTicks(mastery: question.mastery),
              Text(masteryLabel(question.mastery), style: _noteStyle(theme)),
            ],
          ),
        ],
      ),
    );
  }
}

class _SuggestedTagCapsule extends StatelessWidget {
  const _SuggestedTagCapsule({
    required this.label,
    required this.enabled,
    this.onTap,
  });

  final String label;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      label: '采用建议标签 $label',
      onTap: enabled ? onTap : null,
      child: GestureDetector(
        key: ValueKey('learning-suggested-tag-$label'),
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: PressFeedback.scale(
          small: true,
          enabled: enabled,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: colors.primarySoft,
              borderRadius: theme.radius.inline,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  FLucideIcons.plus,
                  size: 12,
                  color: enabled ? colors.primary : colors.onSurfaceVariant,
                ),
                const SizedBox(width: 3),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.text.labelMedium.copyWith(
                      color: enabled ? colors.primary : colors.onSurfaceVariant,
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

class _TagChip extends StatelessWidget {
  const _TagChip({required this.label, this.onRemove});

  final String label;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    if (onRemove == null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: theme.colors.surfaceContainerHigh,
          borderRadius: theme.radius.inline,
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.text.labelMedium.copyWith(color: theme.colors.onSurface),
        ),
      );
    }
    return Stack(
      alignment: Alignment.centerLeft,
      children: [
        // 视觉胶囊保持紧凑，但移除叉号的真实可点区域按 44dp 留足（02 第 5 节）。
        Container(
          margin: const EdgeInsets.symmetric(vertical: 8),
          padding: const EdgeInsets.only(
            left: 10,
            right: 34,
            top: 5,
            bottom: 5,
          ),
          decoration: BoxDecoration(
            color: theme.colors.surfaceContainerHigh,
            borderRadius: theme.radius.inline,
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.text.labelMedium.copyWith(
              color: theme.colors.onSurface,
            ),
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          child: Semantics(
            button: true,
            label: '移除标签 $label',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onRemove,
              child: PressFeedback.scale(
                small: true,
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Align(
                    alignment: const Alignment(0.25, 0),
                    child: Icon(
                      FLucideIcons.x,
                      size: 14,
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _QuestionImage extends StatelessWidget {
  const _QuestionImage({
    required this.path,
    required this.width,
    required this.height,
  });

  final String path;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      image: true,
      label: '查看题图',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showImagePreview(context, path),
        child: PressFeedback.scale(
          child: ImageThumbnail(
            path: path,
            width: width,
            height: height,
            errorLabel: '找不到题图',
          ),
        ),
      ),
    );
  }
}

/// 草稿里的作答图片：点缩略图预览，右上角叉号单独移除一张。
class QuizDraftImages extends StatelessWidget {
  const QuizDraftImages({
    super.key,
    required this.paths,
    this.onRemove,
    this.size = 64,
  });

  final List<String> paths;
  final ValueChanged<int>? onRemove;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (var index = 0; index < paths.length; index++)
          _AnswerImageTile(
            key: ValueKey('learning-draft-image-$index'),
            path: paths[index],
            size: size,
            label: '查看作答图片',
            onRemove: onRemove == null ? null : () => onRemove!(index),
            removeKey: ValueKey('learning-draft-image-remove-$index'),
          ),
      ],
    );
  }
}

/// 只读的作答图片：按内容哈希取本机缓存文件，点缩略图预览。
class QuizAttemptImages extends StatelessWidget {
  const QuizAttemptImages({
    super.key,
    required this.hashes,
    this.size = 60,
    this.label = '查看作答图片',
  });

  final List<String> hashes;
  final String label;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (hashes.isEmpty) return const SizedBox.shrink();
    final paths = [
      for (final hash in hashes) AppScope.of(context).paths.resolveImage(hash),
    ];
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (var index = 0; index < paths.length; index++)
          _AnswerImageTile(
            key: ValueKey('learning-answer-image-$index'),
            path: paths[index],
            size: size,
            label: label,
          ),
      ],
    );
  }
}

/// 一张作答图片：缩略图、可选的移除按钮；点按打开大图预览。
class _AnswerImageTile extends StatelessWidget {
  const _AnswerImageTile({
    super.key,
    required this.path,
    required this.size,
    required this.label,
    this.onRemove,
    this.removeKey,
  });

  final String path;
  final double size;
  final String label;
  final VoidCallback? onRemove;
  final Key? removeKey;

  @override
  Widget build(BuildContext context) {
    final remove = onRemove;
    return SizedBox(
      width: size + (remove == null ? 0 : 14),
      height: size + (remove == null ? 0 : 14),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            bottom: 0,
            child: Semantics(
              button: true,
              image: true,
              label: label,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => showImagePreview(context, path),
                child: PressFeedback.scale(
                  child: ImageThumbnail(
                    path: path,
                    width: size,
                    height: size,
                    errorLabel: '找不到图片',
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
                key: removeKey,
                label: '移除作答图片',
                onPressed: remove,
              ),
            ),
        ],
      ),
    );
  }
}

/// 我的草稿：自动保存状态、多行编辑区、作答图片与可选的思路。
class QuizDraftEditor extends StatelessWidget {
  const QuizDraftEditor({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.enabled,
    required this.status,
    required this.showNotes,
    required this.onToggleNotes,
    required this.solutionController,
    this.images = const [],
    this.onRemoveImage,
    this.onCamera,
    this.onGallery,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool enabled;
  final DraftSaveStatus status;
  final bool showNotes;
  final VoidCallback onToggleNotes;
  final TextEditingController solutionController;

  /// 作答图片的本机路径；为空时不画缩略图。
  final List<String> images;
  final ValueChanged<int>? onRemoveImage;

  /// 拍照与相册入口；为空时不显示（例如提交之后只读的草稿）。
  final VoidCallback? onCamera;
  final VoidCallback? onGallery;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('我的草稿', style: theme.text.sectionTitle)),
            _SaveStatus(status: status),
          ],
        ),
        const SizedBox(height: 8),
        forui.FTextField(
          key: const ValueKey('learning-answer-draft'),
          control: .managed(controller: controller),
          focusNode: focusNode,
          enabled: enabled,
          minLines: 5,
          maxLines: 12,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          hint: '在这里写步骤',
        ),
        if (images.isNotEmpty) ...[
          const SizedBox(height: 8),
          QuizDraftImages(
            paths: images,
            onRemove: enabled ? onRemoveImage : null,
          ),
        ],
        const SizedBox(height: 4),
        if (onCamera != null || onGallery != null)
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              forui.FButton(
                key: const ValueKey('learning-draft-camera'),
                variant: forui.FButtonVariant.ghost,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: enabled ? onCamera : null,
                prefix: const Icon(FLucideIcons.camera, size: 16),
                child: const Text('拍照'),
              ),
              forui.FButton(
                key: const ValueKey('learning-draft-gallery'),
                variant: forui.FButtonVariant.ghost,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: enabled ? onGallery : null,
                prefix: const Icon(FLucideIcons.images, size: 16),
                child: const Text('相册'),
              ),
            ],
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: forui.FButton(
            key: const ValueKey('learning-notes-toggle'),
            variant: forui.FButtonVariant.ghost,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: enabled ? onToggleNotes : null,
            child: Text(showNotes ? '收起思路' : '思路（可选）'),
          ),
        ),
        if (showNotes) ...[
          const SizedBox(height: 4),
          forui.FTextField(
            key: const ValueKey('learning-solution-draft'),
            control: .managed(controller: solutionController),
            enabled: enabled,
            minLines: 2,
            maxLines: 5,
            keyboardType: TextInputType.multiline,
            hint: '记录思路或卡点（可选）',
          ),
        ],
      ],
    );
  }
}

class _SaveStatus extends StatelessWidget {
  const _SaveStatus({required this.status});

  final DraftSaveStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    switch (status) {
      case DraftSaveStatus.idle:
        return const SizedBox.shrink();
      case DraftSaveStatus.saving:
        return Text('保存中…', style: _noteStyle(theme));
      case DraftSaveStatus.saved:
        return Text('已自动保存', style: _noteStyle(theme));
      case DraftSaveStatus.failed:
        return Text(
          '未保存',
          style: _noteStyle(theme).copyWith(color: theme.colors.attention),
        );
    }
  }
}

/// 草稿聚焦时出现的数学符号栏，点按把符号插到光标处。
class QuizSymbolBar extends StatelessWidget {
  const QuizSymbolBar({super.key, required this.onSymbol});

  final ValueChanged<String> onSymbol;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return SizedBox(
      height: 48,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        itemCount: quizMathSymbols.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final symbol = quizMathSymbols[index];
          return Semantics(
            button: true,
            label: '插入 $symbol',
            child: GestureDetector(
              key: ValueKey('learning-symbol-$symbol'),
              behavior: HitTestBehavior.opaque,
              onTap: () => onSymbol(symbol),
              child: PressFeedback.scale(
                child: Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(
                    color: theme.colors.primarySoft,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: theme.radius.control,
                    ),
                  ),
                  child: Text(
                    symbol,
                    style: theme.text.bodyLarge.copyWith(
                      fontSize: 18,
                      fontWeight: FontWeight.w500,
                      color: theme.colors.primary,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 一张提示或讲解卡：左侧提醒色竖线、类型标签与正文。
class QuizHintCard extends StatelessWidget {
  const QuizHintCard({
    super.key,
    this.label = '提示',
    this.text,
    this.child,
    this.status,
  });

  final String label;
  final String? text;
  final Widget? child;
  final String? status;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final settled = text?.trim();
    final content =
        child ??
        (settled == null || settled.isEmpty
            ? null
            : QuizReplyBody(text: settled));
    if (content == null) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: theme.colors.attention, width: 3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                label,
                style: theme.text.labelLarge.copyWith(
                  color: theme.colors.attention,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (status != null) ...[
                const SizedBox(width: 8),
                Flexible(child: Text(status!, style: _noteStyle(theme))),
              ],
            ],
          ),
          const SizedBox(height: 4),
          content,
        ],
      ),
    );
  }
}

/// 帮助与批改的正文：生成中读取 [buffer]，生成完显示这一次保存的 [text]。
///
/// 两种状态返回同一层 [MarkdownText]，收尾时只把它从流式改为完整态，正文
/// 连同已经排好的段落原地落定；生成期间也只重建这一块正文。
class QuizReplyBody extends StatefulWidget {
  const QuizReplyBody({
    super.key,
    this.buffer,
    this.text,
    this.showWaiting = true,
  }) : assert(buffer != null || text != null);

  /// 正在生成的正文、阶段与收尾信号；为空时显示 [text]。
  final StreamingReplyBuffer? buffer;

  /// 生成结束后的完整正文；生成中不使用。
  final String? text;
  final bool showWaiting;

  @override
  State<QuizReplyBody> createState() => _QuizReplyBodyState();
}

class _QuizReplyBodyState extends State<QuizReplyBody> {
  Listenable? _listening;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(covariant QuizReplyBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.buffer != widget.buffer) _listen();
  }

  void _listen() {
    _listening?.removeListener(_changed);
    final buffer = widget.buffer;
    _listening = buffer == null
        ? null
        : Listenable.merge([buffer.text, buffer.phase, buffer.settling]);
    _listening?.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _listening?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final buffer = widget.buffer;
    if (buffer == null) {
      final text = widget.text?.trim() ?? '';
      if (text.isEmpty) return const SizedBox.shrink();
      return MarkdownText(text, large: false);
    }
    final text = buffer.text.value;
    if (text.trim().isEmpty) {
      if (!widget.showWaiting) return const SizedBox.shrink();
      final theme = context.zhixin;
      return Row(
        children: [
          const forui.FCircularProgress(),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              answerPhaseLabel(buffer.phase.value),
              style: _noteStyle(theme),
            ),
          ),
        ],
      );
    }
    return MarkdownText(
      text,
      streaming: true,
      large: false,
      phase: buffer.phase.value,
      settling: buffer.settling.value,
      fadeBudget: buffer.fadeBudget,
    );
  }
}

/// 确认之后留在底部的回执条：一行说明与“撤销”。
class QuizReceiptBar extends StatelessWidget {
  const QuizReceiptBar({
    super.key,
    required this.onUndo,
    this.enabled = true,
    this.message = '已更新掌握度与复习日期',
  });

  final VoidCallback onUndo;
  final bool enabled;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Container(
      key: const ValueKey('learning-receipt'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.only(left: 14, right: 4),
      decoration: theme.cardDecoration,
      child: Row(
        children: [
          Icon(FLucideIcons.circleCheck, size: 18, color: theme.colors.primary),
          const SizedBox(width: 8),
          Expanded(child: Text(message, style: _noteStyle(theme))),
          forui.FButton(
            key: const ValueKey('learning-receipt-undo'),
            variant: forui.FButtonVariant.ghost,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: enabled ? onUndo : null,
            child: const Text('撤销'),
          ),
        ],
      ),
    );
  }
}

/// 批改视图：模型判定与依据、我的作答、错在哪、参考解法、历次作答、可直接改判
/// 的对错、掌握度建议与手动改档、下次复习日期。
class QuizCorrectionView extends StatefulWidget {
  const QuizCorrectionView({
    super.key,
    required this.form,
    required this.verdict,
    required this.manualMastery,
    required this.plan,
    required this.now,
    required this.confirmed,
    required this.applied,
    required this.enabled,
    required this.onSelectVerdict,
    required this.onSelectMastery,
    required this.onClearMasteryOverride,
    required this.onContinueEditing,
    this.gradingBody,
    this.gradeActions,
    this.notice,
  });

  final CorrectionForm form;

  /// 用户选定的对错；为空表示未判定，模型判 partial/uncertain 时也不预选。
  final bool? verdict;
  final QuestionMastery? manualMastery;
  final MasteryPlan plan;
  final DateTime now;
  final bool confirmed;
  final MasteryTransition? applied;
  final bool enabled;
  final ValueChanged<bool> onSelectVerdict;
  final ValueChanged<QuestionMastery> onSelectMastery;
  final VoidCallback onClearMasteryOverride;
  final VoidCallback onContinueEditing;
  final Widget? gradingBody;
  final Widget? gradeActions;
  final Widget? notice;

  @override
  State<QuizCorrectionView> createState() => _QuizCorrectionViewState();
}

class _QuizCorrectionViewState extends State<QuizCorrectionView> {
  final GlobalKey _errorLineKey = GlobalKey();

  void _scrollToErrorLine() {
    final target = _errorLineKey.currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      alignment: 0.25,
      duration: context.reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 220),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final form = widget.form;
    final verdict = widget.verdict;
    final manualMastery = widget.manualMastery;
    final plan = widget.plan;
    final now = widget.now;
    final confirmed = widget.confirmed;
    final applied = widget.applied;
    final enabled = widget.enabled;
    final onSelectVerdict = widget.onSelectVerdict;
    final onSelectMastery = widget.onSelectMastery;
    final onClearMasteryOverride = widget.onClearMasteryOverride;
    final onContinueEditing = widget.onContinueEditing;
    final gradingBody = widget.gradingBody;
    final gradeActions = widget.gradeActions;
    final notice = widget.notice;
    final result = form.modelResult;
    final hasVerdict =
        form.graded && result != null && result != AttemptModelResult.unknown;
    final transition = confirmed
        ? (applied ?? plan.transition)
        : plan.transition;
    final lines = form.answerLines;
    final errorIndex = hasVerdict && result != AttemptModelResult.correct
        ? form.errorLineIndex
        : null;
    final correctVerdict = hasVerdict && result == AttemptModelResult.correct;
    final editable = enabled && !confirmed && !form.grading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (notice != null)
          Padding(padding: const EdgeInsets.only(bottom: 12), child: notice),
        if (form.grading) ...[
          Row(
            children: [
              const forui.FCircularProgress(),
              const SizedBox(width: 10),
              Expanded(child: Text('正在批改这次的作答…', style: theme.text.bodyMedium)),
            ],
          ),
          if (gradingBody != null) ...[const SizedBox(height: 8), gradingBody],
        ] else if (hasVerdict) ...[
          Text(
            verdictLabel(result),
            style: theme.text.headlineSmall.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (form.gradeText.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            MarkdownText(form.gradeText.trim(), large: false),
          ],
        ] else if (form.gradeAttempted) ...[
          InlineNotice(
            message: form.gradeNotice ?? '未能生成批改，请手动判定或重试。',
            tone: NoticeTone.failure,
            margin: EdgeInsets.zero,
          ),
          if (form.gradeText.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            MarkdownText(form.gradeText.trim(), large: false),
          ],
          if (gradeActions != null) ...[
            const SizedBox(height: 8),
            gradeActions,
          ],
        ] else ...[
          Text('未启用自动批改，请手动判定。', style: _noteStyle(theme)),
        ],
        const SizedBox(height: 22),
        Row(
          children: [
            Expanded(child: Text('我的作答', style: theme.text.sectionTitle)),
            if (errorIndex != null)
              Semantics(
                container: true,
                button: true,
                label: '定位到第 ${errorIndex + 1} 行有误',
                excludeSemantics: true,
                onTap: _scrollToErrorLine,
                child: GestureDetector(
                  key: const ValueKey('learning-error-line-jump'),
                  behavior: HitTestBehavior.opaque,
                  onTap: _scrollToErrorLine,
                  child: PressFeedback.dim(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '第 ${errorIndex + 1} 行有误',
                            style: theme.text.labelMedium.copyWith(
                              color: theme.colors.attention,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            FLucideIcons.locateFixed,
                            size: 13,
                            color: theme.colors.attention,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        _AnswerLines(
          lines: lines,
          errorIndex: errorIndex,
          errorLineKey: _errorLineKey,
        ),
        if (form.images.isNotEmpty) ...[
          const SizedBox(height: 8),
          QuizAttemptImages(hashes: form.images),
        ],
        if (hasVerdict) ...[
          const SizedBox(height: 14),
          if (correctVerdict)
            Text('没有发现错误', style: theme.text.bodyMedium)
          else ...[
            if (form.wrongWhereText case final where?)
              _LabeledBlock(label: '错在哪', value: where),
            if (form.modelBasis.trim().isNotEmpty)
              _LabeledBlock(label: '依据', value: form.modelBasis.trim()),
          ],
        ],
        const SizedBox(height: 14),
        if (form.referenceSolution.trim().isNotEmpty)
          QuizFold(
            title: '参考解法',
            child: MarkdownText(form.referenceSolution.trim(), large: false),
          ),
        if (form.history.isEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                Expanded(child: Text('历次作答', style: theme.text.sectionTitle)),
                Text('第一次做', style: _noteStyle(theme)),
              ],
            ),
          )
        else
          QuizFold(
            title: '历次作答',
            trailing: '${form.history.length} 次',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, attempt) in form.history.indexed)
                  _HistoryAttemptRow(
                    attempt: attempt,
                    mastery: form.historyMasteries[index],
                  ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        Text('判定', style: theme.text.sectionTitle),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _VerdictPill(
              key: const ValueKey('learning-verdict-correct'),
              label: '做对了',
              selected: verdict == true,
              enabled: editable,
              onPressed: () => onSelectVerdict(true),
            ),
            _VerdictPill(
              key: const ValueKey('learning-verdict-wrong'),
              label: '做错了',
              selected: verdict == false,
              enabled: editable,
              onPressed: () => onSelectVerdict(false),
            ),
          ],
        ),
        if (!confirmed && !form.grading) ...[
          const SizedBox(height: 8),
          Text(
            _verdictHint(result, hasVerdict, verdict),
            style: _noteStyle(theme),
          ),
        ],
        const SizedBox(height: 20),
        Text('掌握度', style: theme.text.sectionTitle),
        const SizedBox(height: 8),
        if (confirmed)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              ZhixinMasteryTicks(mastery: transition.mastery),
              Text(
                masteryLabel(transition.mastery),
                style: theme.text.labelLarge.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          )
        else
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              ZhixinMasteryTicks(mastery: form.masteryBefore),
              Text(
                masteryLabel(form.masteryBefore),
                style: theme.text.labelLarge.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Icon(
                FLucideIcons.arrowRight,
                size: 16,
                color: theme.colors.onSurfaceVariant,
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: ZhixinMasteryTicks(
                  mastery: plan.mastery,
                  onChanged: editable ? onSelectMastery : null,
                ),
              ),
              Text(
                masteryLabel(plan.mastery),
                style: theme.text.labelLarge.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colors.primary,
                ),
              ),
            ],
          ),
        if (!confirmed) ...[
          const SizedBox(height: 2),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            runSpacing: 2,
            children: [
              Text('点四格可以改档', style: _noteStyle(theme)),
              if (form.suggestedMastery case final suggested?
                  when suggested != QuestionMastery.unknown)
                Text('建议：${masteryLabel(suggested)}', style: _noteStyle(theme)),
              if (manualMastery != null)
                forui.FButton(
                  key: const ValueKey('learning-clear-mastery-override'),
                  variant: forui.FButtonVariant.ghost,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: editable ? onClearMasteryOverride : null,
                  child: const Text('按建议掌握度'),
                ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text('下次复习', style: _noteStyle(theme)),
            Text(
              nextReviewText(transition.nextReviewAt, now),
              style: theme.text.bodyMedium.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (!confirmed)
          forui.FButton(
            key: const ValueKey('learning-continue-editing'),
            variant: forui.FButtonVariant.ghost,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: enabled ? onContinueEditing : null,
            child: const Text('继续修改'),
          ),
      ],
    );
  }

  /// 判定区的一句说明：模型给没给结论、用户选没选，分开写清楚。
  static String _verdictHint(
    AttemptModelResult? result,
    bool hasVerdict,
    bool? verdict,
  ) {
    if (hasVerdict) {
      final label = verdictLabel(result!);
      if (verdict == null) return '批改结果「$label」，请手动选择对错，或直接确认按未判定记录。';
      return '批改结果「$label」，可修改，确认后按所选结算。';
    }
    if (verdict == null) return '选择对错，或直接确认按未判定记录。';
    return '确认后按所选结算。';
  }
}

class _AnswerLines extends StatelessWidget {
  const _AnswerLines({required this.lines, this.errorIndex, this.errorLineKey});

  final List<String> lines;
  final int? errorIndex;
  final GlobalKey? errorLineKey;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final error = errorIndex;
    return Container(
      decoration: theme.cardDecoration,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < lines.length; i++)
            KeyedSubtree(
              key: error == i ? errorLineKey : null,
              child: Container(
                key: ValueKey('learning-answer-line-${i + 1}'),
                margin: const EdgeInsets.symmetric(vertical: 2),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                decoration: error == i
                    ? BoxDecoration(
                        color: theme.colors.attentionContainer,
                        borderRadius: theme.radius.inline,
                      )
                    : null,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 22,
                      child: Text(
                        '${i + 1}',
                        style: theme.text.figureSmall.copyWith(
                          fontWeight: FontWeight.w600,
                          color: error == i
                              ? theme.colors.onAttentionContainer
                              : theme.colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        lines[i].isEmpty ? ' ' : lines[i],
                        style: theme.text.bodyLarge.copyWith(height: 1.55),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _LabeledBlock extends StatelessWidget {
  const _LabeledBlock({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 56,
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(label, style: _noteStyle(theme)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              style: theme.text.bodyMedium.copyWith(height: 1.6),
            ),
          ),
        ],
      ),
    );
  }
}

/// 判定二选一的一格：做对了与做错了；模型预选或用户改判都落在这里。
class _VerdictPill extends StatelessWidget {
  const _VerdictPill({
    super.key,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onPressed : null,
        child: PressFeedback.scale(
          enabled: enabled,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 72),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: ShapeDecoration(
              color: selected ? theme.colors.primarySoft : theme.colors.card,
              shape: RoundedSuperellipseBorder(
                borderRadius: theme.radius.pill,
                side: BorderSide(
                  color: selected
                      ? theme.colors.primary
                      : theme.colors.outlineVariant,
                ),
              ),
            ),
            child: Text(
              label,
              style: theme.text.labelLarge.copyWith(
                color: selected
                    ? theme.colors.primary
                    : enabled
                    ? theme.colors.onSurface
                    : theme.colors.onSurfaceVariant,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HistoryAttemptRow extends StatelessWidget {
  const _HistoryAttemptRow({required this.attempt, required this.mastery});

  final Attempt attempt;
  final QuestionMastery mastery;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final at = attempt.submittedAt ?? attempt.createdAt;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 68,
                child: Text(
                  at == null ? '日期未知' : monthDay(at),
                  style: _noteStyle(theme),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  attemptSummary(attempt),
                  style: theme.text.bodyMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 76),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 2,
              children: [
                Text('当时掌握度', style: _noteStyle(theme)),
                ZhixinMasteryTicks(mastery: mastery),
                Text(masteryLabel(mastery), style: _noteStyle(theme)),
              ],
            ),
          ),
          if (attempt.imageHashes.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 76, top: 6),
              child: QuizAttemptImages(hashes: attempt.imageHashes, size: 44),
            ),
        ],
      ),
    );
  }
}

/// 编辑题目：题干与参考解法。
class QuestionEditorDialog extends StatefulWidget {
  const QuestionEditorDialog({
    super.key,
    this.initialTitle = '',
    this.allowEmpty = false,
    required this.initialStem,
    required this.initialSolution,
  });

  final String initialTitle;
  final bool allowEmpty;
  final String initialStem;
  final String initialSolution;

  @override
  State<QuestionEditorDialog> createState() => _QuestionEditorDialogState();
}

class _QuestionEditorDialogState extends State<QuestionEditorDialog> {
  late final TextEditingController _title;
  late final TextEditingController _stem;
  late final TextEditingController _solution;
  String? _stemError;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.initialTitle);
    _stem = TextEditingController(text: widget.initialStem);
    _solution = TextEditingController(text: widget.initialSolution);
  }

  @override
  void dispose() {
    _title.dispose();
    _stem.dispose();
    _solution.dispose();
    super.dispose();
  }

  void _save() {
    if (!widget.allowEmpty && _stem.text.trim().isEmpty) {
      setState(() => _stemError = '题干不能为空');
      return;
    }
    Navigator.of(context).pop(
      QuestionEditResult(
        title: _title.text.trim(),
        stem: _stem.text.trim(),
        referenceSolution: _solution.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ZhixinDialogLayout(
      title: const Text('编辑题目'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          forui.FTextField(
            key: const ValueKey('question-edit-title'),
            control: .managed(controller: _title),
            label: const Text('题目标题（可选）'),
          ),
          const SizedBox(height: 12),
          forui.FTextField(
            key: const ValueKey('question-edit-stem'),
            control: .managed(
              controller: _stem,
              onChange: (_) {
                if (_stemError != null && _stem.text.trim().isNotEmpty) {
                  setState(() => _stemError = null);
                }
              },
            ),
            minLines: 2,
            maxLines: 6,
            label: const Text('题干'),
            error: _stemError == null ? null : Text(_stemError!),
          ),
          const SizedBox(height: 12),
          forui.FTextField(
            key: const ValueKey('question-edit-solution'),
            control: .managed(controller: _solution),
            minLines: 2,
            maxLines: 6,
            label: const Text('参考解法（可选）'),
            hint: '提交后可展开查看',
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _save),
      ],
    );
  }
}

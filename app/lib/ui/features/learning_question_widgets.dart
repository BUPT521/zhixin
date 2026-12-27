/// 题目页的展示部件：题卡、作答草稿、提示卡、订正视图与编辑对话框。
///
/// 页面只负责取数、保存、请求与状态切换；这里不读写数据，所有颜色、字号与圆角
/// 都从 `context.zhixin` 取，深浅色、主题色与大字号因此共用同一份口径。
library;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../shared/voice_input.dart';
import '../../app_scope.dart';
import '../../application/learning_service.dart' show SuggestedTagProposal;
import '../../application/similar_questions.dart';
import '../../domain/models/material.dart' show materialPosition;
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
import 'records_filter_sheet.dart' show showRecordsMasterySheet;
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
    this.materialSources = const QuestionMaterialSources(),
    this.onOpenMaterialSources,
    this.history = const [],
    this.otherDrafts = const [],
    this.showReference = false,
    this.showOrigin = true,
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
  final QuestionMaterialSources materialSources;
  final VoidCallback? onOpenMaterialSources;
  final List<Attempt> history;
  final List<Attempt> otherDrafts;
  final bool showReference;
  final bool showOrigin;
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
    final sources = materialSources.available;
    final attempt = history.firstOrNull;
    return Container(
      key: const ValueKey('learning-question-card'),
      decoration: theme.cardDecoration,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (imagePaths.isEmpty)
            body
          else if (question.stem.trim().isEmpty) ...[
            if (question.title.trim().isNotEmpty)
              QuestionBody(title: question.title, stem: ''),
            for (final path in imagePaths)
              Padding(
                padding: EdgeInsets.symmetric(vertical: theme.space.xs),
                child: LayoutBuilder(
                  builder: (_, box) => _QuestionImage(
                    path: path,
                    width: box.maxWidth,
                    height: box.maxWidth.clamp(140.0, 300.0),
                    fit: BoxFit.contain,
                  ),
                ),
              ),
          ] else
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
          if (sources.length > 1) ...[
            const SizedBox(height: 8),
            quizButton(
              label: '材料出处 · ${sources.length} 处',
              variant: forui.FButtonVariant.ghost,
              onPress: onOpenMaterialSources,
            ),
          ] else if (question.pageNo != null ||
              question.materialId != null) ...[
            const SizedBox(height: 8),
            quizButton(
              label: question.pageNo == null
                  ? '查看关联材料'
                  : '关联材料${materialPosition(question.pageNo)}',
              variant: forui.FButtonVariant.ghost,
              onPress: sources.isNotEmpty || onOpenMaterialSources != null
                  ? onOpenMaterialSources
                  : question.materialId == null
                  ? null
                  : () {
                      final id = question.materialId!;
                      final n = question.pageNo;
                      if (n == null ||
                          context
                                  .findAncestorStateOfType<SourcePanesState>()
                                  ?.locate(id, n) !=
                              true) {
                        openMaterial(context, id, pageNo: n);
                      }
                    },
            ),
          ],
          if (sources.isNotEmpty && sources.first.pageNo != null)
            Text(
              '题目求助时参考《${sources.first.title}》${materialPosition(sources.first.pageNo)}',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          if (materialSources.hasDeleted)
            Text(
              sources.isEmpty ? '材料出处已删除' : '另有材料出处已删除',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          if (materialSources.hasUnavailable)
            Text(
              sources.isEmpty ? '材料出处暂不可用' : '另有材料出处暂不可用',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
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
          if (question.mastery.isRated || question.nextReviewAt != null) ...[
            const SizedBox(height: 4),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                if (question.mastery.isRated) ...[
                  ZhixinMasteryTicks(mastery: question.mastery),
                  Text(
                    question.mastery.label,
                    style: theme.text.labelLarge.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (question.nextReviewAt case final due?)
                  Text('建议${monthDay(due)}复习', style: _noteStyle(theme)),
              ],
            ),
          ],
          if (attempt != null) ...[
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
          if (history.isNotEmpty) _AttemptHistory(history: history),
          if (otherDrafts.isNotEmpty)
            QuizFold(
              title: '其他草稿',
              trailing: '${otherDrafts.length} 份',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final draft in otherDrafts)
                    _HistoryAttemptRow(attempt: draft),
                ],
              ),
            ),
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
              if (question.mastery.isRated) ...[
                ZhixinMasteryTicks(mastery: question.mastery),
                Text(question.mastery.label, style: _noteStyle(theme)),
              ],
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
    this.fit = BoxFit.cover,
  });

  final BoxFit fit;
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
            fit: fit,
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

/// 可选作答，纸面照片和文字可以同时保存。
class QuizDraftEditor extends StatelessWidget {
  const QuizDraftEditor({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.enabled,
    required this.status,
    required this.expanded,
    required this.onToggle,
    this.addingImage = false,
    this.imageProgress,
    this.images = const [],
    this.onRemoveImage,
    this.onCamera,
    this.onGallery,
  });

  final TextEditingController controller;
  final bool addingImage;
  final Widget? imageProgress;
  final FocusNode focusNode;
  final bool enabled;
  final DraftSaveStatus status;
  final bool expanded;
  final VoidCallback onToggle;

  /// 作答图片的本机路径；为空时不画缩略图。
  final List<String> images;
  final ValueChanged<int>? onRemoveImage;

  /// 拍照与相册入口。
  final VoidCallback? onCamera;
  final VoidCallback? onGallery;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: theme.space.sm,
          children: [
            quizButton(
              key: const ValueKey('learning-answer-toggle'),
              variant: forui.FButtonVariant.secondary,
              prefix: Icon(
                expanded ? FLucideIcons.chevronUp : FLucideIcons.plus,
                size: 18,
              ),
              label: expanded ? '收起作答' : '添加作答',
              onPress: enabled ? onToggle : null,
            ),
            _SaveStatus(status: status),
          ],
        ),
        if (expanded) ...[
          SizedBox(height: theme.space.sm),
          if (onCamera != null || onGallery != null || images.isNotEmpty) ...[
            DecoratedBox(
              key: const ValueKey('learning-draft-photos'),
              decoration: ShapeDecoration(
                color: theme.colors.card,
                shape: RoundedSuperellipseBorder(
                  borderRadius: theme.radius.card,
                ),
              ),
              child: Padding(
                padding: EdgeInsets.all(theme.space.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        if (onCamera != null)
                          Expanded(
                            child: quizButton(
                              key: const ValueKey('learning-draft-camera'),
                              variant: forui.FButtonVariant.secondary,
                              label: '拍照',
                              prefix: const Icon(FLucideIcons.camera, size: 20),
                              onPress: enabled && !addingImage
                                  ? onCamera
                                  : null,
                              expand: true,
                            ),
                          ),
                        if (onCamera != null && onGallery != null)
                          SizedBox(width: theme.space.sm),
                        if (onGallery != null)
                          Expanded(
                            child: quizButton(
                              key: const ValueKey('learning-draft-gallery'),
                              variant: forui.FButtonVariant.ghost,
                              label: '相册',
                              prefix: const Icon(FLucideIcons.images, size: 20),
                              onPress: enabled && !addingImage
                                  ? onGallery
                                  : null,
                              expand: true,
                            ),
                          ),
                      ],
                    ),
                    if (images.isNotEmpty) ...[
                      SizedBox(height: theme.space.sm),
                      QuizDraftImages(
                        paths: images,
                        size: 90,
                        onRemove: enabled ? onRemoveImage : null,
                      ),
                    ],
                    ?imageProgress,
                  ],
                ),
              ),
            ),
            SizedBox(height: theme.space.md),
          ],
          forui.FTextField(
            suffixBuilder: voiceSuffix(
              controller,
              enabled: enabled && !addingImage,
            ),
            key: const ValueKey('learning-answer-draft'),
            control: .managed(controller: controller),
            focusNode: focusNode,
            enabled: enabled,
            minLines: 1,
            maxLines: 12,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
            hint: '写下答案或解题过程',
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
    this.message = '已记录这次作答',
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

  /// 用户选定的对错；为空表示未判定。
  final bool? verdict;
  final QuestionMastery? manualMastery;
  final MasteryTransition plan;
  final DateTime now;
  final bool confirmed;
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
    final hasText = form.answer.trim().isNotEmpty;
    final hasError =
        hasVerdict &&
        (result == AttemptModelResult.wrong ||
            result == AttemptModelResult.partial);
    final errorIndex = hasText && hasError ? form.errorLineIndex : null;
    final gradeText = form.gradeText.trim();
    final where = hasError ? form.wrongWhereText : null;
    final basis = form.modelBasis.trim();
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
          Wrap(
            spacing: theme.space.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('AI 批改', style: _noteStyle(theme)),
              Text(
                verdictLabel(result),
                style: theme.text.headlineSmall.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          if (gradeText.isNotEmpty) ...[
            const SizedBox(height: 6),
            MarkdownText(gradeText, large: false),
          ],
        ] else if (form.gradeAttempted) ...[
          InlineNotice(
            message: form.gradeNotice ?? '批改未完成。可以重试，或直接保存作答。',
            tone: NoticeTone.failure,
            margin: EdgeInsets.zero,
          ),
          if (gradeText.isNotEmpty) ...[
            const SizedBox(height: 8),
            MarkdownText(gradeText, large: false),
          ],
          if (gradeActions != null) ...[
            const SizedBox(height: 8),
            gradeActions,
          ],
        ] else if (form.selfRated && confirmed)
          Text(
            verdict == true ? '做对了' : '做错了',
            style: theme.text.headlineSmall,
          ),
        if (hasText || form.images.isNotEmpty) ...[
          if (form.gradeAttempted || form.selfRated) const SizedBox(height: 22),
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
          if (hasText) ...[
            const SizedBox(height: 8),
            _AnswerLines(
              lines: form.answerLines,
              errorIndex: errorIndex,
              errorLineKey: _errorLineKey,
            ),
          ],
          if (form.images.isNotEmpty) ...[
            const SizedBox(height: 8),
            QuizAttemptImages(hashes: form.images, size: hasText ? 64 : 120),
          ],
        ],
        const SizedBox(height: 14),
        if (where != null && where != gradeText)
          _LabeledBlock(label: '错在哪', value: where),
        if (hasVerdict &&
            basis.isNotEmpty &&
            basis != gradeText &&
            basis != where)
          _LabeledBlock(label: '依据', value: basis),
        if (form.referenceSolution.trim().isNotEmpty)
          QuizFold(
            title: '参考解法',
            child: MarkdownText(form.referenceSolution.trim(), large: false),
          ),
        if (form.history.isNotEmpty) _AttemptHistory(history: form.history),
        if (confirmed && !form.selfRated && verdict != null) ...[
          const SizedBox(height: 16),
          Text(verdict ? '我的判定：做对了' : '我的判定：做错了', style: theme.text.bodyMedium),
        ],
        if (!confirmed && !form.grading) ...[
          const SizedBox(height: 16),
          Text('我的判定（可选）', style: theme.text.sectionTitle),
          const SizedBox(height: 8),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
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
              if (verdict != null)
                forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  mainAxisSize: MainAxisSize.min,
                  onPress: editable ? () => onSelectVerdict(verdict) : null,
                  child: const Text('取消判定'),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              if (manualMastery != null)
                Text(
                  manualMastery.isRated
                      ? '掌握度：${manualMastery.label}'
                      : '将清除掌握度',
                  style: theme.text.bodyMedium,
                ),
              forui.FButton(
                key: const ValueKey('learning-select-mastery'),
                variant: forui.FButtonVariant.ghost,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: !editable
                    ? null
                    : () => showRecordsMasterySheet(
                        context,
                        selected: plan.mastery,
                        editing: true,
                        onSelected: (value) {
                          if (mounted && value != null) onSelectMastery(value);
                        },
                      ),
                child: Text(plan.mastery.isRated ? '调整掌握度' : '添加掌握度'),
              ),
              if (manualMastery != null)
                forui.FButton(
                  key: const ValueKey('learning-clear-mastery-override'),
                  variant: forui.FButtonVariant.ghost,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: editable ? onClearMasteryOverride : null,
                  child: const Text('取消更改'),
                ),
            ],
          ),
          if (form.suggestedMastery case final suggested?
              when suggested.isRated && suggested != plan.mastery)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text('AI 建议：${suggested.label}', style: _noteStyle(theme)),
                forui.FButton(
                  key: const ValueKey('learning-adopt-mastery'),
                  variant: forui.FButtonVariant.ghost,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: editable ? () => onSelectMastery(suggested) : null,
                  child: const Text('采用'),
                ),
              ],
            ),
          if (manualMastery == QuestionMastery.mastered) ...[
            const SizedBox(height: 8),
            Text('确认后不再建议复习这道题', style: _noteStyle(theme)),
          ] else if (plan.nextReviewAt case final due?
              when verdict != null || manualMastery?.isRated == true) ...[
            const SizedBox(height: 8),
            Text(
              '建议复习时间：${nextReviewText(due, now)}',
              style: _noteStyle(theme),
            ),
          ],
        ],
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

/// 对错均由用户选择，再次点按已选中的选项可以取消判定。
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
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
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
      ),
    );
  }
}

class _AttemptHistory extends StatelessWidget {
  const _AttemptHistory({required this.history});

  final List<Attempt> history;

  @override
  Widget build(BuildContext context) => QuizFold(
    title: '历次作答',
    trailing: '${history.length} 次',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final attempt in history) _HistoryAttemptRow(attempt: attempt),
      ],
    ),
  );
}

class _HistoryAttemptRow extends StatelessWidget {
  const _HistoryAttemptRow({required this.attempt});

  final Attempt attempt;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final at = attempt.submittedAt ?? attempt.updatedAt ?? attempt.createdAt;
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
                  attempt.isOpen ? '未提交' : attemptSummary(attempt),
                  style: theme.text.bodyMedium,
                ),
              ),
            ],
          ),
          if (attempt.fullAnswerText.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 76, top: 6),
              child: Text(attempt.fullAnswerText, style: theme.text.bodyMedium),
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
    this.imageHashes = const [],
    required this.initialStem,
    required this.initialSolution,
  });

  final String initialTitle;
  final List<String> imageHashes;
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
    if (widget.imageHashes.isEmpty && _stem.text.trim().isEmpty) {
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
          if (widget.imageHashes.isNotEmpty) ...[
            QuizAttemptImages(
              hashes: widget.imageHashes,
              size: 96,
              label: '查看题图',
            ),
            const SizedBox(height: 12),
          ],
          forui.FTextField(
            key: const ValueKey('question-edit-title'),
            control: .managed(controller: _title),
            label: const Text('题目标题（可选）'),
          ),
          const SizedBox(height: 12),
          forui.FTextField(
            suffixBuilder: voiceSuffix(_stem),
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
            label: Text(widget.imageHashes.isEmpty ? '题干' : '题干（可选）'),
            error: _stemError == null ? null : Text(_stemError!),
          ),
          const SizedBox(height: 12),
          forui.FTextField(
            suffixBuilder: voiceSuffix(_solution),
            key: const ValueKey('question-edit-solution'),
            control: .managed(controller: _solution),
            minLines: 2,
            maxLines: 6,
            label: const Text('参考解法（可选）'),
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

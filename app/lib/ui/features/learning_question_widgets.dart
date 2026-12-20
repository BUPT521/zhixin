/// 题目页的展示部件：题卡、草稿与符号栏、提示卡、订正视图与编辑对话框。
///
/// 页面只负责取数、保存、请求与状态切换；这里不读写数据，所有颜色、字号与圆角
/// 都从 `context.zhixin` 取，深浅色、主题色与大字号因此共用同一份口径。
library;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/question.dart';
import '../../domain/rules/time_format.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_ticks.dart';
import '../shared/image_preview.dart';
import '../shared/markdown_text.dart';
import '../shared/streaming_reply.dart';
import '../shared/workspace_widgets.dart';
import 'learning_question_parts.dart';
import 'source_panes.dart';
import 'navigation.dart';

/// 页面里的按钮：统一最小点按高度 48 dp，文字单行不换行，窄屏由布局决定是否换行。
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
  style: forui.FButtonStyleDelta.delta(
    contentStyle: const .delta(
      constraints: BoxConstraints(minWidth: 48, minHeight: 48),
    ),
  ),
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

TextStyle _noteStyle(ZhixinTheme theme) => theme.text.bodySmall.copyWith(
  fontSize: 13,
  color: theme.colors.onSurfaceVariant,
);

TextStyle _sectionTitleStyle(ZhixinTheme theme) =>
    theme.text.titleSmall.copyWith(fontSize: 16, fontWeight: FontWeight.w600);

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
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  Expanded(
                    child: Text(widget.title, style: _sectionTitleStyle(theme)),
                  ),
                  if (trailing != null) ...[
                    Text(trailing, style: _noteStyle(theme)),
                    const SizedBox(width: 8),
                  ],
                  Icon(
                    _open ? FLucideIcons.chevronUp : FLucideIcons.chevronDown,
                    size: 18,
                    color: theme.colors.onSurfaceVariant,
                  ),
                ],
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

/// 题卡：题干、题图缩略图、知识点、掌握度四格与文字。
///
/// 防剧透时 [hidden] 为真，卡底只留一行锁形说明；参考解法、来源讨论与上次作答
/// 都不出现，菜单里也没有绕过的入口。订正视图通过 [showReference] 等开关复用
/// 同一张题卡，参考解法统一放在订正内容里折叠。
class QuizQuestionCard extends StatelessWidget {
  const QuizQuestionCard({
    super.key,
    required this.question,
    required this.hidden,
    this.imagePaths = const [],
    this.originConversationId,
    this.originTitle,
    this.lastAttempt,
    this.showReference = false,
    this.showOrigin = true,
    this.showLastAttempt = true,
    this.onOpenDiscussion,
    this.onEditTags,
  });

  final Question question;
  final bool hidden;
  final List<String> imagePaths;
  final String? originConversationId;
  final String? originTitle;
  final Attempt? lastAttempt;
  final bool showReference;
  final bool showOrigin;
  final bool showLastAttempt;
  final VoidCallback? onOpenDiscussion;
  final VoidCallback? onEditTags;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final stem = question.displayStem;
    final reference = question.referenceSolution.trim();
    final origin = originConversationId;
    final attempt = lastAttempt;
    return Container(
      key: const ValueKey('learning-question-card'),
      decoration: ShapeDecoration(
        color: theme.colors.card,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(20),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  stem,
                  style: theme.text.bodyLarge.copyWith(
                    fontSize: 18,
                    height: 1.55,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (imagePaths.isNotEmpty) ...[
                const SizedBox(width: 12),
                _QuestionImage(path: imagePaths.first, width: 76, height: 76),
              ],
            ],
          ),
          if (imagePaths.length > 1) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final path in imagePaths.skip(1))
                  _QuestionImage(path: path, width: 104, height: 88),
              ],
            ),
          ],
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
                _TagChip(label: tag.name, onTap: onEditTags),
              if (question.tags.isEmpty && onEditTags == null)
                Text('未加知识点', style: _noteStyle(theme)),
              if (onEditTags != null)
                _TagChip(label: '+ 标签', onTap: onEditTags),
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
          if (!hidden &&
              showLastAttempt &&
              attempt != null &&
              attempt.submitted) ...[
            const SizedBox(height: 8),
            Text(
              '上次作答：${attemptSummary(attempt)}'
              '${attempt.submittedAt == null ? '' : ' · ${monthDay(attempt.submittedAt!)}'}',
              style: _noteStyle(theme),
            ),
          ],
          if (!hidden && showOrigin && origin != null) ...[
            const SizedBox(height: 4),
            Semantics(
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onOpenDiscussion,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      Icon(
                        FLucideIcons.messageCircle,
                        size: 16,
                        color: theme.colors.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '来自讨论：${_originLabel(originTitle)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.text.bodyMedium.copyWith(
                            color: theme.colors.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          if (hidden)
            Container(
              margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.only(top: 10),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: theme.colors.outlineVariant),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    FLucideIcons.lock,
                    size: 15,
                    color: theme.colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '参考解法、历次作答和来源讨论已隐藏，提交后显示',
                      style: _noteStyle(theme),
                    ),
                  ),
                ],
              ),
            )
          else if (showReference && reference.isNotEmpty) ...[
            const SizedBox(height: 8),
            QuizFold(
              title: '参考解法',
              child: MarkdownText(reference, large: false),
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

class _TagChip extends StatelessWidget {
  const _TagChip({required this.label, this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: theme.colors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: theme.colors.outlineVariant),
      ),
      child: Text(
        label,
        style: theme.text.labelMedium.copyWith(color: theme.colors.onSurface),
      ),
    );
    if (onTap == null) return chip;
    return Semantics(
      button: true,
      label: '编辑知识点 $label',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(widthFactor: 1, heightFactor: 1, child: chip),
        ),
      ),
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
    final theme = context.zhixin;
    return Semantics(
      button: true,
      image: true,
      label: '查看题图',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showImagePreview(context, path),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: width,
            height: height,
            color: theme.colors.surface,
            child: ImageThumbnail(
              path: path,
              width: width,
              height: height,
              errorLabel: '本机没有这张题图',
            ),
          ),
        ),
      ),
    );
  }
}

/// 我的草稿：自动保存状态、多行编辑区与可选的思路笔记。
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
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool enabled;
  final DraftSaveStatus status;
  final bool showNotes;
  final VoidCallback onToggleNotes;
  final TextEditingController solutionController;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('我的草稿', style: _sectionTitleStyle(theme))),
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
          hint: '在这里写步骤，可以随时离开，草稿会留着',
        ),
        const SizedBox(height: 4),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: forui.FButton(
            key: const ValueKey('learning-notes-toggle'),
            variant: forui.FButtonVariant.ghost,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: enabled ? onToggleNotes : null,
            child: Text(showNotes ? '收起思路与笔记' : '思路与笔记（可选）'),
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
            hint: '写出卡在哪里、用了什么方法，提交后一并保留',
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
              child: Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: theme.colors.card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: theme.colors.outlineVariant),
                ),
                child: Text(
                  symbol,
                  style: theme.text.bodyLarge.copyWith(
                    fontSize: 18,
                    fontWeight: FontWeight.w500,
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

/// 提示阶梯：五格对应 L1–L5，已交付的格子填满，旁边始终有文字。
class QuizHintLadder extends StatelessWidget {
  const QuizHintLadder({super.key, required this.level});

  final int level;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final label = level <= 0 ? '还没用提示' : '已用到 L$level';
    return Row(
      children: [
        Text('提示', style: _sectionTitleStyle(theme)),
        const SizedBox(width: 10),
        ZhixinHintTicks(level: level),
        const SizedBox(width: 10),
        Flexible(child: Text(label, style: _noteStyle(theme))),
      ],
    );
  }
}

/// 一张提示卡：左侧提醒色竖线、L 编号与正文。
class QuizHintCard extends StatelessWidget {
  const QuizHintCard({
    super.key,
    required this.level,
    this.text,
    this.child,
    this.status,
  });

  final int level;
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
      key: ValueKey('learning-hint-card-$level'),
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
                'L$level',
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

/// 检查这一步的结果卡：标题写明“检查第 N 行”，正文流式或最终展示。
class QuizCheckCard extends StatelessWidget {
  const QuizCheckCard({
    super.key,
    required this.title,
    this.status,
    this.child,
  });

  final String title;
  final String? status;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Container(
      key: const ValueKey('learning-check-card'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: theme.colors.card,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                FLucideIcons.search,
                size: 16,
                color: theme.colors.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(child: Text(title, style: _sectionTitleStyle(theme))),
              if (status != null) Text(status!, style: _noteStyle(theme)),
            ],
          ),
          if (child != null) ...[const SizedBox(height: 8), child!],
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
      decoration: ShapeDecoration(
        color: theme.colors.card,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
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

/// 订正视图：模型结论、我的作答、错在哪与依据、参考解法、历次作答、自评、
/// 掌握度建议与手动改档、下次复习日期。
class QuizCorrectionView extends StatelessWidget {
  const QuizCorrectionView({
    super.key,
    required this.form,
    required this.selected,
    required this.manualMastery,
    required this.plan,
    required this.now,
    required this.confirmed,
    required this.applied,
    required this.enabled,
    required this.onSelectSelfEval,
    required this.onSelectMastery,
    required this.onClearMasteryOverride,
    required this.onContinueEditing,
    required this.onArrangeReview,
    this.gradingBody,
    this.gradeActions,
    this.notice,
  });

  final CorrectionForm form;
  final SelfEvaluation? selected;
  final QuestionMastery? manualMastery;
  final MasteryPlan plan;
  final DateTime now;
  final bool confirmed;
  final MasteryTransition? applied;
  final bool enabled;
  final ValueChanged<SelfEvaluation> onSelectSelfEval;
  final ValueChanged<QuestionMastery> onSelectMastery;
  final VoidCallback onClearMasteryOverride;
  final VoidCallback onContinueEditing;
  final VoidCallback onArrangeReview;
  final Widget? gradingBody;
  final Widget? gradeActions;
  final Widget? notice;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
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
          if (gradingBody != null) ...[const SizedBox(height: 8), gradingBody!],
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
            message: form.gradeNotice ?? '模型这次没有给出批改结论，可以自己判断对错，或重新批改。',
            tone: NoticeTone.failure,
            margin: EdgeInsets.zero,
          ),
          if (form.gradeText.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            MarkdownText(form.gradeText.trim(), large: false),
          ],
          if (gradeActions != null) ...[
            const SizedBox(height: 8),
            gradeActions!,
          ],
        ] else ...[
          Text('这次没有模型批改，自评和对照参考解法照常可用。', style: _noteStyle(theme)),
        ],
        const SizedBox(height: 22),
        Row(
          children: [
            Expanded(child: Text('我的作答', style: _sectionTitleStyle(theme))),
            if (errorIndex != null)
              Text(
                '第 ${errorIndex + 1} 行有误',
                style: theme.text.labelMedium.copyWith(
                  color: theme.colors.attention,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        _AnswerLines(lines: lines, errorIndex: errorIndex),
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
                Expanded(child: Text('历次作答', style: _sectionTitleStyle(theme))),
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
        Text('这次算', style: _sectionTitleStyle(theme)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final evaluation in SelfEvaluation.values)
              _SelfEvalPill(
                key: ValueKey('learning-self-eval-${evaluation.name}'),
                evaluation: evaluation,
                selected: selected == evaluation,
                enabled: editable,
                onPressed: () => onSelectSelfEval(evaluation),
              ),
          ],
        ),
        if (!confirmed && !form.grading) ...[
          const SizedBox(height: 8),
          if (selected == SelfEvaluation.undecided &&
              needsUndecidedReason(result))
            Text(
              '「${verdictLabel(result!)}」不会替你判对错。选一项，或者直接确认、保持原档。',
              style: _noteStyle(theme),
            )
          else if (selected == null)
            Text('选一项，或者直接确认、保持原档。', style: _noteStyle(theme)),
        ],
        const SizedBox(height: 20),
        Text('掌握度', style: _sectionTitleStyle(theme)),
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
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            if (!confirmed)
              forui.FButton(
                key: const ValueKey('learning-continue-editing'),
                variant: forui.FButtonVariant.ghost,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: enabled ? onContinueEditing : null,
                child: const Text('继续修改'),
              ),
            forui.FButton(
              key: const ValueKey('learning-arrange-review'),
              variant: forui.FButtonVariant.ghost,
              size: forui.FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: enabled ? onArrangeReview : null,
              prefix: const Icon(FLucideIcons.calendarPlus, size: 16),
              child: const Text('安排复习'),
            ),
          ],
        ),
      ],
    );
  }
}

class _AnswerLines extends StatelessWidget {
  const _AnswerLines({required this.lines, this.errorIndex});

  final List<String> lines;
  final int? errorIndex;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final error = errorIndex;
    return Container(
      decoration: ShapeDecoration(
        color: theme.colors.card,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < lines.length; i++)
            Container(
              key: ValueKey('learning-answer-line-${i + 1}'),
              margin: const EdgeInsets.symmetric(vertical: 2),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              decoration: error == i
                  ? BoxDecoration(
                      color: theme.colors.attentionContainer,
                      borderRadius: BorderRadius.circular(8),
                    )
                  : null,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 22,
                    child: Text(
                      '${i + 1}',
                      style: theme.text.figures.copyWith(
                        fontSize: 13,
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

class _SelfEvalPill extends StatelessWidget {
  const _SelfEvalPill({
    super.key,
    required this.evaluation,
    required this.selected,
    required this.enabled,
    required this.onPressed,
  });

  final SelfEvaluation evaluation;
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
        child: Container(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 72),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: ShapeDecoration(
            color: selected ? theme.colors.primarySoft : theme.colors.card,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(24),
              side: BorderSide(
                color: selected
                    ? theme.colors.primary
                    : theme.colors.outlineVariant,
              ),
            ),
          ),
          child: Text(
            evaluation.label,
            style: theme.text.labelLarge.copyWith(
              color: selected
                  ? theme.colors.onPrimaryContainer
                  : enabled
                  ? theme.colors.onSurface
                  : theme.colors.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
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
        ],
      ),
    );
  }
}

/// 编辑知识点标签的对话框。
///
/// 输入控制器由对话框自己持有：`showZhixinDialog` 返回时退场动画还没有走完，
/// 调用方在那时 dispose 会让退场中的输入框继续使用已释放的控制器。
class TagEditorDialog extends StatefulWidget {
  const TagEditorDialog({super.key, required this.initialText});

  final String initialText;

  @override
  State<TagEditorDialog> createState() => _TagEditorDialogState();
}

class _TagEditorDialogState extends State<TagEditorDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ZhixinDialogLayout(
      title: const Text('编辑知识点标签'),
      content: forui.FTextField(
        control: .managed(controller: _controller),
        label: const Text('标签名（逗号或空格分隔）'),
        hint: '例如：极限、洛必达法则',
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(
          context,
          label: '保存',
          onPress: () => Navigator.of(context).pop(_controller.text),
        ),
      ],
    );
  }
}

/// 编辑题目：题干、参考解法与知识点。
class QuestionEditorDialog extends StatefulWidget {
  const QuestionEditorDialog({
    super.key,
    required this.initialStem,
    required this.initialSolution,
    required this.initialTags,
  });

  final String initialStem;
  final String initialSolution;
  final String initialTags;

  @override
  State<QuestionEditorDialog> createState() => _QuestionEditorDialogState();
}

class _QuestionEditorDialogState extends State<QuestionEditorDialog> {
  late final TextEditingController _stem;
  late final TextEditingController _solution;
  late final TextEditingController _tags;

  @override
  void initState() {
    super.initState();
    _stem = TextEditingController(text: widget.initialStem);
    _solution = TextEditingController(text: widget.initialSolution);
    _tags = TextEditingController(text: widget.initialTags);
  }

  @override
  void dispose() {
    _stem.dispose();
    _solution.dispose();
    _tags.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ZhixinDialogLayout(
      title: const Text('编辑题目'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          forui.FTextField(
            key: const ValueKey('question-edit-stem'),
            control: .managed(controller: _stem),
            minLines: 2,
            maxLines: 6,
            label: const Text('题干'),
          ),
          const SizedBox(height: 12),
          forui.FTextField(
            key: const ValueKey('question-edit-solution'),
            control: .managed(controller: _solution),
            minLines: 2,
            maxLines: 6,
            label: const Text('参考解法（可选）'),
            hint: '提交后在订正视图的折叠里显示',
          ),
          const SizedBox(height: 12),
          forui.FTextField(
            key: const ValueKey('question-edit-tags'),
            control: .managed(controller: _tags),
            label: const Text('知识点（逗号或空格分隔）'),
            hint: '例如：分部积分、定积分',
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(
          context,
          label: '保存',
          onPress: () {
            final tags = _tags.text
                .split(RegExp(r'[,，、\s]+'))
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList(growable: false);
            Navigator.of(context).pop(
              QuestionEditResult(
                stem: _stem.text,
                referenceSolution: _solution.text.trim(),
                tagNames: tags,
              ),
            );
          },
        ),
      ],
    );
  }
}

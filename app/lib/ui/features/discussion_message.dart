import 'package:flutter/services.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../ai/llm_client.dart';
import '../../application/discussion_service.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/material.dart' show Citation;
import '../design/haptics.dart';
import '../shared/image_preview.dart';
import '../shared/markdown_text.dart';
import '../shared/streaming_reply.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_toast.dart';
import '../design/zhixin_icon_button.dart';

/// 讨论卡片统一使用的圆角：题卡、提案卡、回执与输入面板同取 20 dp。
const BorderRadius discussionCardRadius = BorderRadius.all(Radius.circular(20));

/// 现代 AI 对话风格的消息条目：
/// - 用户消息：右对齐紧凑气泡；
/// - 助手回答：无外框直排正文，直接铺在画布上，配折叠引用区与快捷复制动作；
/// - 查找命中：整条消息外圈平滑亮起主色描边与浅底。
///
/// 回答不写角色名，也不画来源图标：同一条讨论里只有用户与搭子两种发声，气泡与
/// 直排正文已经把两者分开。需要说明的只有停止、中断与截断这些状态，用标签写在
/// 正文上方；失败说明与恢复入口在下方同一条提示里。
class DiscussionMessage extends StatelessWidget {
  const DiscussionMessage({
    super.key,
    required this.message,
    required this.imagePath,
    this.onOpenCitation,
    this.highlighted = false,
    this.searchActive = false,
    this.justSettled = false,
  });

  final ChatMessage message;
  final String Function(String) imagePath;
  final ValueChanged<Citation>? onOpenCitation;

  /// 讨论内查找的当前一处：整条消息带底色与描边，切到下一处后随之消失。
  final bool highlighted;

  /// 讨论内查找开启期间允许平滑过渡高亮框，平时跳过 AnimatedContainer 与圆角边框分配。
  final bool searchActive;

  /// 刚从流式生成气泡接管而来：正文保持稳定不重播淡入，只让下方附带动作轻柔出现。
  final bool justSettled;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (message.hasImages)
          Wrap(
            spacing: theme.space.sm,
            runSpacing: theme.space.sm,
            children: [
              for (final path in message.imageHashes)
                Semantics(
                  button: true,
                  image: true,
                  label: '查看原图',
                  child: PressFeedback.scale(
                    scale: 0.96,
                    child: GestureDetector(
                      onTap: () => showImagePreview(context, imagePath(path)),
                      child: ZhixinHero(
                        tag: ZhixinHeroTags.image(imagePath(path)),
                        child: DecoratedBox(
                          position: DecorationPosition.foreground,
                          decoration: ShapeDecoration(
                            shape: RoundedSuperellipseBorder(
                              borderRadius: theme.radius.control,
                              side: BorderSide(
                                color: theme.colors.outlineVariant,
                                width: 0.5,
                              ),
                            ),
                          ),
                          child: ClipRSuperellipse(
                            borderRadius: theme.radius.control,
                            child: ImageThumbnail(
                              path: imagePath(path),
                              width: 160,
                              height: 120,
                              errorLabel: '本机没有这张原图',
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        if (message.content.trim().isNotEmpty) ...[
          if (message.hasImages) SizedBox(height: theme.space.gap),
          MarkdownText(message.content, large: true),
        ],
      ],
    );

    final Widget body;
    if (message.role != MessageRole.assistant) {
      body = _UserBubble(isUser: message.isUser, child: content);
    } else {
      final citations = DiscussionService.citationsOf(message)
          .where((citation) => citation.quote.isNotEmpty)
          .toList(growable: false);
      body = _AssistantReply(
        status: message.stopped
            ? '已停止生成'
            : message.interrupted
            ? '生成中断'
            : message.truncated
            ? '回答被截断'
            : null,
        statusTone: message.stopped
            ? TagTone.muted
            : message.interrupted || message.truncated
            ? TagTone.attention
            : TagTone.neutral,
        copyText: message.content.trim().isEmpty ? null : message.content,
        justSettled: justSettled,
        children: [
          content,
          if (citations.isNotEmpty) ...[
            SizedBox(height: theme.space.xs),
            if (justSettled)
              FadeIn(
                rise: false,
                child: _CitationsBlock(
                  messageId: message.id,
                  citations: citations,
                  onOpenCitation: onOpenCitation,
                ),
              )
            else
              _CitationsBlock(
                messageId: message.id,
                citations: citations,
                onOpenCitation: onOpenCitation,
              ),
          ],
        ],
      );
    }

    if (!highlighted && !searchActive) {
      return RepaintBoundary(child: body);
    }

    return RepaintBoundary(
      child: AnimatedContainer(
        duration: context.motionOf(theme.motion.fast),
        curve: theme.motion.move,
        decoration: ShapeDecoration(
          color: highlighted
              ? theme.colors.primaryContainer.withValues(alpha: 0.35)
              : Colors.transparent,
          shape: RoundedSuperellipseBorder(
            borderRadius: theme.radius.card,
            side: BorderSide(
              color: highlighted ? theme.colors.primary : Colors.transparent,
              width: highlighted ? 1.5 : 0,
            ),
          ),
        ),
        padding: highlighted ? EdgeInsets.all(theme.space.xs) : EdgeInsets.zero,
        child: body,
      ),
    );
  }
}

/// 助手直排回答区块：无外框卡片，直接铺在画布上，降低长文阅读时的嵌套压迫感。
class _AssistantReply extends StatelessWidget {
  const _AssistantReply({
    this.status,
    this.statusTone = TagTone.neutral,
    this.copyText,
    this.justSettled = false,
    required this.children,
  });

  final String? status;
  final TagTone statusTone;
  final String? copyText;
  final bool justSettled;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final copyButton = copyText == null
        ? null
        : Align(
            alignment: AlignmentDirectional.centerStart,
            child: _CopyReplyButton(text: copyText!),
          );
    // 上方不再有可见的角色名与图标，读屏仍要听得出这一段是搭子的回答。
    return Semantics(
      label: '搭子的回答',
      container: true,
      explicitChildNodes: true,
      child: Padding(
        padding: EdgeInsets.only(top: theme.space.xs, bottom: theme.space.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (status != null) ...[
              // 没有抬头，只剩这枚状态标签压在正文上方；间距与原来抬头的行高一致。
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: StatusTag(status!, tone: statusTone),
              ),
              SizedBox(height: theme.space.sm),
            ],
            ...children,
            if (copyButton != null) ...[
              SizedBox(height: theme.space.xs),
              if (justSettled)
                FadeIn(rise: false, child: copyButton)
              else
                copyButton,
            ],
          ],
        ),
      ),
    );
  }
}

class _CopyReplyButton extends StatefulWidget {
  const _CopyReplyButton({required this.text});

  final String text;

  @override
  State<_CopyReplyButton> createState() => _CopyReplyButtonState();
}

class _CopyReplyButtonState extends State<_CopyReplyButton> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    ZhixinHaptics.selection();
    if (!mounted) return;
    setState(() => _copied = true);
    showToast(context, '已复制回答');
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Semantics(
      button: true,
      label: '复制回答',
      onTap: _copy,
      excludeSemantics: true,
      child: PressFeedback.scale(
        scale: 0.94,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            onTap: _copy,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedSwitcher(
                    duration: context.motionOf(theme.motion.fast),
                    transitionBuilder: (child, animation) =>
                        ScaleTransition(scale: animation, child: child),
                    child: Icon(
                      _copied ? FLucideIcons.check : FLucideIcons.copy,
                      key: ValueKey(_copied),
                      size: 14,
                      color: _copied ? colors.primary : colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 4),
                  AnimatedDefaultTextStyle(
                    duration: context.motionOf(theme.motion.fast),
                    curve: theme.motion.move,
                    style: theme.text.labelMedium.copyWith(
                      color: _copied ? colors.primary : colors.onSurfaceVariant,
                    ),
                    child: Text(_copied ? '已复制' : '复制'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CitationsBlock extends StatelessWidget {
  const _CitationsBlock({
    required this.messageId,
    required this.citations,
    this.onOpenCitation,
  });

  final String messageId;
  final List<Citation> citations;
  final ValueChanged<Citation>? onOpenCitation;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, citation) in citations.indexed)
          CitationStrip(
            key: PageStorageKey((messageId, index)),
            citation: citation,
            onOpen:
                onOpenCitation == null ||
                    citation.materialId.isEmpty ||
                    citation.pageNo <= 0
                ? null
                : () => onOpenCitation!(citation),
          ),
      ],
    );
  }
}

/// 一条引用条：材料名、页码与核对状态写在一行，点按打开材料定位。
///
/// 已核对用主色勾与“原文已核对”，待核实用提醒色叹号与“待核实”，不靠颜色
/// 单独表达状态；右侧的展开钮查看引文全文，待核实时同时说明与原文对不上。
class CitationStrip extends StatefulWidget {
  const CitationStrip({super.key, required this.citation, this.onOpen});

  final Citation citation;
  final VoidCallback? onOpen;

  @override
  State<CitationStrip> createState() => _CitationStripState();
}

class _CitationStripState extends State<CitationStrip> {
  /// 展开过一次之后才把引文正文放进树里，避免收起状态下提前排版整段引文。
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final citation = widget.citation;
    final onOpen = widget.onOpen;
    final theme = context.zhixin;
    final colors = theme.colors;
    final title = (citation.materialTitle?.trim().isNotEmpty ?? false)
        ? citation.materialTitle!.trim()
        : '材料';
    final statusColor = citation.verified ? colors.primary : colors.attention;
    final statusLabel = citation.verified ? '原文已核对' : '待核实';
    void toggle() => setState(() => _open = !_open);
    final quoteStyle = theme.text.bodySmall.copyWith(
      color: colors.onSurfaceVariant,
      height: 1.6,
    );
    return Padding(
      padding: EdgeInsets.only(top: theme.space.sm),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.card,
          shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: theme.radius.control,
                splashFactory: NoSplash.splashFactory,
                highlightColor: Colors.transparent,
                onTap: onOpen ?? toggle,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 2, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.text.bodySmall.copyWith(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: colors.onSurface,
                                ),
                              ),
                            ),
                            SizedBox(width: theme.space.sm),
                            Flexible(
                              child: Text(
                                '第 ${citation.pageNo} 页',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.text.bodySmall.copyWith(
                                  fontSize: 13,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(width: theme.space.xs),
                      Icon(
                        citation.verified
                            ? FLucideIcons.check
                            : FLucideIcons.circleAlert,
                        size: 14,
                        color: statusColor,
                      ),
                      SizedBox(width: theme.space.xs),
                      Text(
                        statusLabel,
                        style: theme.text.labelMedium.copyWith(
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                      ),
                      ZhixinIconButton(
                        tooltip: _open ? '收起引文' : '展开引文',
                        icon: _open
                            ? FLucideIcons.chevronUp
                            : FLucideIcons.chevronDown,
                        size: forui.FButtonSizeVariant.sm,
                        onPressed: toggle,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (_open)
              Padding(
                padding: EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!citation.verified) ...[
                      Text(
                        '这段引文与材料原文对不上，标为待核实；可以打开原文逐字对照。',
                        style: theme.text.bodySmall.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      SizedBox(height: theme.space.xs),
                    ],
                    SelectionArea(
                      child: Text(citation.quote, style: quoteStyle),
                    ),
                    if (onOpen != null) ...[
                      SizedBox(height: theme.space.xs),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: forui.FButton(
                          variant: forui.FButtonVariant.ghost,
                          size: forui.FButtonSizeVariant.sm,
                          mainAxisSize: MainAxisSize.min,
                          onPress: onOpen,
                          child: const Text('打开材料原文'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 还没有写入记录的回答：边生成边显示，完成后由正式消息替换。
class StreamingMessage extends StatefulWidget {
  const StreamingMessage({
    super.key,
    required this.text,
    this.phase,
    this.settling = false,
    this.fadeBudget,
  });

  final String text;
  final AnswerPhase? phase;
  final bool settling;
  final FadeBudget? fadeBudget;

  @override
  State<StreamingMessage> createState() => _StreamingMessageState();
}

class _StreamingMessageState extends State<StreamingMessage> {
  bool _sawEmpty = false;

  @override
  void initState() {
    super.initState();
    _sawEmpty = widget.text.trim().isEmpty;
  }

  @override
  void didUpdateWidget(covariant StreamingMessage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text.trim().isEmpty) _sawEmpty = true;
  }

  @override
  Widget build(BuildContext context) {
    final empty = widget.text.trim().isEmpty;
    Widget body;
    if (empty) {
      final phase = widget.phase;
      body = StreamingWaitingIndicator(
        label: phase == null ? '正在回答' : answerPhaseLabel(phase),
      );
    } else {
      final markdown = MarkdownText(
        widget.text,
        streaming: true,
        large: true,
        phase: widget.phase,
        settling: widget.settling,
        fadeBudget: widget.fadeBudget,
      );
      body = _sawEmpty ? FadeIn(rise: false, child: markdown) : markdown;
    }
    return _AssistantReply(children: [body]);
  }
}

/// 记忆、建议、回执与学习页帮助共用的卡片外壳。
class DiscussionCard extends StatelessWidget {
  const DiscussionCard({
    super.key,
    required this.margin,
    required this.icon,
    required this.title,
    required this.children,
    this.status,
    this.iconTone = TagTone.accent,
    this.statusTone = TagTone.neutral,
  });

  final EdgeInsetsGeometry margin;
  final IconData icon;
  final String title;
  final List<Widget> children;
  final String? status;
  final TagTone iconTone;
  final TagTone statusTone;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            LeadingIcon(icon, tone: iconTone, size: 32),
            SizedBox(width: theme.space.sm),
            Expanded(
              child: Wrap(
                spacing: theme.space.sm,
                runSpacing: theme.space.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    title,
                    style: theme.text.titleSmall.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (status != null) StatusTag(status!, tone: statusTone),
                ],
              ),
            ),
          ],
        ),
        SizedBox(height: theme.space.sm),
        ...children,
      ],
    );
    return Padding(
      padding: margin,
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
          child: context.reduceMotion
              ? body
              : AnimatedSize(
                  alignment: Alignment.topCenter,
                  duration: theme.motion.standard,
                  curve: theme.motion.move,
                  child: body,
                ),
        ),
      ),
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.isUser, required this.child});

  final bool isUser;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final side = BorderSide(color: theme.colors.outlineVariant, width: 0.7);
    final tinted = isUser && !MediaQuery.highContrastOf(context);
    final fill = isUser ? theme.colors.primaryContainer : theme.colors.card;
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: EdgeInsets.only(bottom: theme.space.md),
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.md + 2,
          vertical: theme.space.sm + 2,
        ),
        constraints: BoxConstraints(
          maxWidth:
              MediaQuery.sizeOf(context).width
                  .clamp(0.0, theme.space.maxWidth) *
              0.80,
        ),
        decoration: ShapeDecoration(
          color: tinted ? null : fill,
          gradient: tinted
              ? LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    fill,
                    Color.alphaBlend(
                      theme.colors.primary.withValues(alpha: 0.08),
                      fill,
                    ),
                  ],
                )
              : null,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadiusDirectional.only(
              topStart: theme.radius.feature.topLeft,
              topEnd: theme.radius.feature.topRight,
              bottomStart: theme.radius.feature.bottomLeft,
              bottomEnd: isUser
                  ? theme.radius.tag.bottomRight
                  : theme.radius.feature.bottomRight,
            ),
            side: isUser ? BorderSide.none : side,
          ),
          shadows: tinted && context.isLight
              ? [
                  BoxShadow(
                    color: theme.colors.primary.withValues(alpha: 0.06),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ]
              : null,
        ),
        child: child,
      ),
    );
  }
}

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../ai/llm_client.dart';
import '../../application/discussion_service.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/material.dart' show Citation;
import '../../domain/rules/discussion_search.dart' show MessageHighlight;
import '../../domain/rules/search_terms.dart' show literalMatchIndex;
import 'material_markdown_highlight.dart';
import '../design/haptics.dart';
import '../design/zhixin_menu.dart';
import '../shared/image_preview.dart';
import '../shared/markdown_text.dart';
import '../shared/streaming_reply.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_toast.dart';
import '../design/zhixin_icon_button.dart';

/// 现代 AI 对话风格的消息条目：
/// - 用户消息：右对齐紧凑气泡；
/// - 助手回答：无外框直排正文，直接铺在画布上，配折叠引用区与快捷复制动作；
/// - 原话查找只标出命中词。从其他记录跳转且没有查找词时标出整条消息。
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
    this.onSaveAsNote,
    this.onAddToQuestion,
    this.noteSaved = false,
    this.questionSaved = false,
    this.highlighted = false,
    this.highlight,
    this.justSettled = false,
    this.progressive = false,
  }) : live = null;

  /// 还在生成的回答。
  ///
  /// 与保存后的回答搭出同一套组件层级：时间线让保存后的消息沿用这条回答的
  /// 列表位置与键，收尾时整条回答原地更新，已经排好版的正文不重建、不重排。
  const DiscussionMessage.live({
    super.key,
    required LiveReply this.live,
    required this.imagePath,
  }) : message = _liveMessage,
       onOpenCitation = null,
       onSaveAsNote = null,
       onAddToQuestion = null,
       noteSaved = false,
       questionSaved = false,
       highlighted = false,
       highlight = null,
       justSettled = false,
       progressive = false;

  static const ChatMessage _liveMessage = ChatMessage(
    id: '',
    conversationId: '',
    role: MessageRole.assistant,
    content: '',
  );

  final ChatMessage message;
  final String Function(String) imagePath;
  final ValueChanged<Citation>? onOpenCitation;

  /// 把这条消息转存成笔记；为空时消息下方不显示入口。
  final ValueChanged<ChatMessage>? onSaveAsNote;

  /// 把这条用户消息收入题库并进入作答；为空时消息下方不显示入口。
  final ValueChanged<ChatMessage>? onAddToQuestion;

  /// 这条消息的转存笔记是否仍然有效：回执撤销之后按钮恢复成“转存为笔记”。
  final bool noteSaved;

  /// 已收入题库的消息可直接查看原题。
  final bool questionSaved;

  /// 生成中的正文与阶段；为空表示这是一条已经保存的消息。
  final LiveReply? live;

  /// 定位到原话时标出命中词。没有查找词的来源跳转只标出整条消息。
  final bool highlighted;
  final MessageHighlight? highlight;

  /// 刚从流式生成气泡接管而来：正文保持稳定不重播淡入，只让下方附带动作轻柔出现。
  final bool justSettled;

  /// 见 [MarkdownText.progressive]。
  final bool progressive;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final content = Column(
      // 回答状态标签收尾时才插到正文前面，按键配对，正文不随之重建。
      key: const ValueKey<String>('content'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (live != null || message.content.trim().isNotEmpty) ...[
          _MessageText(
            text: message.content,
            live: live,
            highlight: highlight,
            progressive: progressive,
          ),
          if (message.hasImages) SizedBox(height: theme.space.gap),
        ],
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
                          child: ImageThumbnail(
                            path: imagePath(path),
                            width: message.content.trim().isEmpty ? 160 : 80,
                            height: message.content.trim().isEmpty ? 120 : 60,
                            errorLabel: '找不到原图',
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
      ],
    );

    final Widget body;
    if (message.role != MessageRole.assistant) {
      final saveNote = onSaveAsNote;
      final addToQuestion = onAddToQuestion;
      final canCopy = message.isUser && message.content.trim().isNotEmpty;
      final canAddQuestion =
          addToQuestion != null &&
          message.isUser &&
          (message.content.trim().isNotEmpty || message.hasImages);
      final canSaveNote = saveNote != null && message.isUser;
      final menu = <ZhixinMenuItem>[
        if (canCopy)
          ZhixinMenuItem(
            icon: FLucideIcons.copy,
            label: '复制消息',
            onSelected: () => _copyText(context, message.content, '已复制消息'),
          ),
        if (canAddQuestion && !questionSaved)
          ZhixinMenuItem(
            icon: FLucideIcons.bookPlus,
            label: '收入题库',
            onSelected: () => addToQuestion(message),
          ),
        if (canSaveNote && !noteSaved)
          ZhixinMenuItem(
            icon: FLucideIcons.fileText,
            label: '转存为笔记',
            onSelected: () => saveNote(message),
          ),
      ];
      final saved = <Widget>[
        if (canAddQuestion && questionSaved)
          _MessageLink(
            icon: FLucideIcons.bookOpen,
            label: '查看题目',
            saved: true,
            onTap: () => addToQuestion(message),
          ),
        if (canSaveNote && noteSaved)
          _MessageLink.note(saved: true, onTap: () => saveNote(message)),
      ];
      body = Padding(
        padding: EdgeInsets.only(bottom: theme.space.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Row(
              mainAxisAlignment: message.isUser
                  ? MainAxisAlignment.end
                  : MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (menu.isNotEmpty) moreMenu(items: menu, label: '消息操作'),
                Flexible(
                  child: _UserBubble(isUser: message.isUser, child: content),
                ),
              ],
            ),
            if (saved.isNotEmpty) Wrap(spacing: 2, children: saved),
          ],
        ),
      );
    } else if (live != null) {
      body = _AssistantReply(children: [content]);
    } else {
      final citations = DiscussionService.citationsOf(message)
          .where((citation) => citation.quote.isNotEmpty)
          .toList(growable: false);
      final saveNote = onSaveAsNote;
      final actions = <Widget>[
        if (message.content.trim().isNotEmpty)
          _CopyReplyButton(text: message.content),
        if (saveNote != null)
          _MessageLink.note(saved: noteSaved, onTap: () => saveNote(message)),
      ];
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
        actions: actions.isEmpty ? null : Wrap(spacing: 2, children: actions),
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

    // 查找不改变消息可用宽度。整条标记只绘制底色和描边，避免正文重新换行。
    if (!highlighted || highlight != null) {
      return RepaintBoundary(child: body);
    }

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: theme.colors.primaryContainer.withValues(alpha: 0.35),
          shape: RoundedSuperellipseBorder(
            borderRadius: theme.radius.card,
            side: BorderSide(color: theme.colors.primary, width: 1.5),
          ),
        ),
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
    this.actions,
    this.justSettled = false,
    required this.children,
  });

  final String? status;
  final TagTone statusTone;

  /// 正文下方的消息操作（复制、转存为笔记）；为空时不显示这一行。
  final Widget? actions;
  final bool justSettled;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final actionRow = actions == null
        ? null
        : Align(alignment: AlignmentDirectional.centerStart, child: actions);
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
            if (actionRow != null) ...[
              SizedBox(height: theme.space.xs),
              if (justSettled)
                FadeIn(rise: false, child: actionRow)
              else
                actionRow,
            ],
          ],
        ),
      ),
    );
  }
}

Future<bool> _copyText(BuildContext context, String text, String notice) async {
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } catch (_) {
    if (context.mounted) showToast(context, '复制失败，请重试');
    return false;
  }
  if (context.mounted) showToast(context, notice);
  return true;
}

class _CopyReplyButton extends StatefulWidget {
  const _CopyReplyButton({required this.text});

  final String text;

  @override
  State<_CopyReplyButton> createState() => _CopyReplyButtonState();
}

class _CopyReplyButtonState extends State<_CopyReplyButton> {
  bool _copied = false;
  bool _copying = false;

  Future<void> _copy() async {
    if (_copying) return;
    _copying = true;
    final copied = await _copyText(context, widget.text, '已复制回答');
    _copying = false;
    if (!mounted) return;
    setState(() => _copied = copied);
    if (!copied) return;
    ZhixinHaptics.selection();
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
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            onTap: _copy,
            borderRadius: theme.radius.inline,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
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

/// 回答可以直接转存，已有题目和笔记从原消息直接打开。
class _MessageLink extends StatelessWidget {
  const _MessageLink({
    required this.icon,
    required this.label,
    required this.saved,
    required this.onTap,
  });
  const _MessageLink.note({required bool saved, required VoidCallback onTap})
    : this(
        icon: saved ? FLucideIcons.notebook : FLucideIcons.fileText,
        label: saved ? '查看笔记' : '转存为笔记',
        saved: saved,
        onTap: onTap,
      );

  final String label;
  final IconData icon;
  final bool saved;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final foreground = saved ? colors.primary : colors.onSurfaceVariant;
    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: PressFeedback.scale(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            onTap: onTap,
            borderRadius: theme.radius.inline,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 14, color: foreground),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      label,
                      style: theme.text.labelMedium.copyWith(color: foreground),
                    ),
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
                child: PressFeedback.tint(
                  suppressible: true,
                  color: colors.pressed,
                  borderRadius: theme.radius.control,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 2, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, constraints) => Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.text.caption.copyWith(
                                      fontWeight: FontWeight.w500,
                                      color: colors.onSurface,
                                    ),
                                  ),
                                ),
                                SizedBox(width: theme.space.sm),
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: constraints.maxWidth * 0.4,
                                  ),
                                  child: Text(
                                    '第 ${citation.pageNo} 页',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.text.caption.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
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
                        SuppressRowHighlight(
                          child: ZhixinIconButton(
                            tooltip: _open ? '收起引文' : '展开引文',
                            icon: _open
                                ? FLucideIcons.chevronUp
                                : FLucideIcons.chevronDown,
                            size: forui.FButtonSizeVariant.sm,
                            onPressed: toggle,
                          ),
                        ),
                      ],
                    ),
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
                        '引文与原文不符，请对照原文',
                        key: const ValueKey('citation-unverified-note'),
                        style: theme.text.caption.copyWith(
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

/// 生成中回答的实时数据：正文、阶段与收尾信号都按帧变化，只让正文这一块
/// 跟着重建。
class LiveReply {
  const LiveReply({
    required this.text,
    this.phase,
    this.settling,
    this.fadeBudget,
  });

  final ValueListenable<String> text;
  final ValueListenable<AnswerPhase>? phase;
  final ValueListenable<bool>? settling;
  final FadeBudget? fadeBudget;
}

/// 还没有写入记录的回答：边生成边显示。讨论时间线用 [DiscussionMessage.live]，
/// 收尾时原地换成保存后的消息；这个组件给只需要显示一段生成中正文的地方用。
class StreamingMessage extends StatelessWidget {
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
  Widget build(BuildContext context) {
    return _AssistantReply(
      children: [
        _MessageText(
          text: text,
          streaming: true,
          phase: phase,
          settling: settling,
          fadeBudget: fadeBudget,
        ),
      ],
    );
  }
}

/// 一条消息的正文：生成中显示等待提示或流式正文，保存后显示完整正文。
///
/// 两种状态返回同一层 [MarkdownText]，生成中由 [live] 驱动重建；从等待提示
/// 切到正文时淡入一次，之后一直保留这层淡入，结构不变，收尾时正文原地更新。
class _MessageText extends StatefulWidget {
  const _MessageText({
    required this.text,
    this.highlight,
    this.live,
    this.streaming = false,
    this.phase,
    this.settling = false,
    this.fadeBudget,
    this.progressive = false,
  });

  final String text;
  final MessageHighlight? highlight;
  final LiveReply? live;
  final bool streaming;
  final AnswerPhase? phase;
  final bool settling;
  final FadeBudget? fadeBudget;
  final bool progressive;

  @override
  State<_MessageText> createState() => _MessageTextState();
}

class _MessageTextState extends State<_MessageText> {
  bool _sawEmpty = false;
  Listenable? _listening;

  bool get _streaming => widget.live != null || widget.streaming;
  String get _text => widget.live?.text.value ?? widget.text;

  @override
  void initState() {
    super.initState();
    _sawEmpty = _streaming && _text.trim().isEmpty;
    _listen();
  }

  @override
  void didUpdateWidget(covariant _MessageText oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.live;
    final next = widget.live;
    if (previous?.text != next?.text ||
        previous?.phase != next?.phase ||
        previous?.settling != next?.settling) {
      _listen();
    }
    if (_streaming && _text.trim().isEmpty) _sawEmpty = true;
  }

  void _listen() {
    _listening?.removeListener(_changed);
    final live = widget.live;
    _listening = live == null
        ? null
        : Listenable.merge([live.text, ?live.phase, ?live.settling]);
    _listening?.addListener(_changed);
  }

  void _changed() {
    setState(() {
      if (_text.trim().isEmpty) _sawEmpty = true;
    });
  }

  @override
  void dispose() {
    _listening?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = _text;
    final live = widget.live;
    final Widget markdown;
    if (_streaming) {
      final phase = live == null ? widget.phase : live.phase?.value;
      if (text.trim().isEmpty) {
        return StreamingWaitingIndicator(
          label: phase == null ? '正在回答' : answerPhaseLabel(phase),
        );
      }
      markdown = MarkdownText(
        text,
        streaming: true,
        large: true,
        phase: phase,
        settling: live == null
            ? widget.settling
            : live.settling?.value ?? false,
        fadeBudget: live == null ? widget.fadeBudget : live.fadeBudget,
      );
    } else if (widget.highlight case final match?) {
      markdown = _matchedText(context, text, match);
    } else {
      markdown = MarkdownText(
        text,
        large: true,
        progressive: widget.progressive,
      );
    }
    return _sawEmpty ? FadeIn(rise: false, child: markdown) : markdown;
  }

  Widget _matchedText(
    BuildContext context,
    String text,
    MessageHighlight match,
  ) {
    final start = match.requireBoundary
        ? literalMatchIndex(text, match.text)
        : text.toLowerCase().indexOf(match.text.toLowerCase());
    final end = start + match.text.length;
    if (start < 0 || end > text.length) return MarkdownText(text, large: true);
    final marked = annotateMaterialMarkdown(
      text,
      findQuery: match.text,
      currentMatchOffset: start,
      requireBoundary: match.requireBoundary,
    );
    if (marked.currentMatchHighlighted) {
      return MarkdownText(
        marked.markdown,
        large: true,
        inlinePatterns: zhixinMaterialHighlightPatterns,
      );
    }
    // 公式和代码内部无法插入 Markdown 标记，查找时用原文定位。
    final theme = context.zhixin;
    return SelectionArea(
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(text: text.substring(0, start)),
            MaterialCurrentMatchSpan(
              text: text.substring(start, end),
              style: TextStyle(
                backgroundColor: theme.colors.attentionContainer,
                color: theme.colors.onAttentionContainer,
              ),
            ),
            TextSpan(text: text.substring(end)),
          ],
        ),
        style: theme.text.bodyLarge,
      ),
    );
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
    this.animateSize = true,
  });

  final EdgeInsetsGeometry margin;
  final IconData icon;
  final String title;
  final List<Widget> children;
  final String? status;
  final TagTone iconTone;
  final TagTone statusTone;

  /// 是否随内容高度变化做平滑过渡；流式生成期间关闭，避免逐字换行反复启动尺寸动画。
  final bool animateSize;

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
    final duration = animateSize
        ? context.motionOf(theme.motion.standard)
        : Duration.zero;
    return Padding(
      padding: margin,
      child: DecoratedBox(
        decoration: theme.cardDecoration,
        child: Padding(
          padding: EdgeInsets.fromLTRB(theme.space.md, 14, theme.space.md, 14),
          child: duration == Duration.zero
              ? body
              : AnimatedSize(
                  alignment: Alignment.topCenter,
                  duration: duration,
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
      widthFactor: 1,
      child: Container(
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
        ),
        child: child,
      ),
    );
  }
}

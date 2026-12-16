import 'dart:io';
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../ai/llm_client.dart';
import '../application/discussion_service.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/material.dart' show Citation;
import 'haptics.dart';
import 'markdown_text.dart';
import 'space_switch_guard.dart';
import 'streaming_reply.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_toast.dart';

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
    final cacheWidth = (160 * MediaQuery.devicePixelRatioOf(context)).round();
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
                                color: theme.colors.outlineVariant.withValues(
                                  alpha: 0.7,
                                ),
                                width: 0.5,
                              ),
                            ),
                          ),
                          child: ClipRSuperellipse(
                            borderRadius: theme.radius.control,
                            child: Image.file(
                              File(imagePath(path)),
                              width: 160,
                              height: 120,
                              cacheWidth: cacheWidth,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => ColoredBox(
                                color: theme.colors.surfaceContainerHigh,
                                child: SizedBox(
                                  width: 160,
                                  height: 120,
                                  child: Center(
                                    child: Text(
                                      '本机没有这张原图',
                                      style: theme.text.bodySmall.copyWith(
                                        color: theme.colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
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
            SizedBox(height: theme.space.md),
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
    final theme = context.zhixin;
    final colors = theme.colors;
    return Container(
      padding: EdgeInsets.all(theme.space.md),
      // 参考依据是一块卡片色的底压在回答下面，与卡片一样靠填充色分层，不另画边；
      // 里面每条引文用抬高表面隔开。
      decoration: ShapeDecoration(
        color: colors.card,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                FLucideIcons.quote,
                size: 14,
                color: colors.onSurfaceVariant,
              ),
              SizedBox(width: theme.space.xs),
              Text(
                '参考依据',
                style: theme.text.labelLarge.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
          SizedBox(height: theme.space.xs),
          for (final (index, citation) in citations.indexed)
            _CitationTile(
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
      ),
    );
  }
}

class _CitationTile extends StatefulWidget {
  const _CitationTile({super.key, required this.citation, this.onOpen});

  final Citation citation;
  final VoidCallback? onOpen;

  @override
  State<_CitationTile> createState() => _CitationTileState();
}

class _CitationTileState extends State<_CitationTile> {
  /// 展开过一次之后才把引文正文放进树里，避免收起状态下提前排版整段引文。
  bool _opened = false;

  @override
  Widget build(BuildContext context) {
    final citation = widget.citation;
    final onOpen = widget.onOpen;
    final theme = context.zhixin;
    final colors = theme.colors;
    return Container(
      margin: EdgeInsets.only(top: theme.space.sm),
      decoration: ShapeDecoration(
        color: colors.surface,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          forui.FAccordion(
            control: forui.FAccordionControl.lifted(
              expanded: (_) => _opened,
              onChange: (_, expanded) => setState(() => _opened = expanded),
            ),
            style: .delta(
              titlePadding: .value(
                EdgeInsets.symmetric(
                  horizontal: theme.space.md,
                  vertical: theme.space.sm,
                ),
              ),
              childPadding: .value(
                EdgeInsets.fromLTRB(
                  theme.space.md,
                  0,
                  theme.space.md,
                  theme.space.sm,
                ),
              ),
              dividerStyle: .delta(color: Colors.transparent),
            ),
            children: [
              forui.FAccordionItem(
                title: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      citation.verified
                          ? FLucideIcons.badgeCheck
                          : FLucideIcons.circleHelp,
                      size: 16,
                      color: citation.verified ? colors.primary : colors.error,
                    ),
                    SizedBox(width: theme.space.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(citation.place, style: theme.text.titleSmall),
                          SizedBox(height: theme.space.xs / 2),
                          Text(
                            citation.verified ? '已核对' : '未能核对',
                            style: theme.text.bodySmall.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                child: _opened
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (!citation.verified)
                            const InlineNotice(
                              message: '这段引文与材料原文对不上，标为未能核对；可以打开原文逐字对照。',
                            ),
                          SelectionArea(
                            child: Text(
                              citation.quote,
                              style: theme.text.bodySmall,
                            ),
                          ),
                        ],
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
          if (onOpen != null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                theme.space.md + 16 + theme.space.sm,
                0,
                theme.space.md,
                theme.space.xs,
              ),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: forui.FTappable.static(
                  onPress: onOpen,
                  behavior: HitTestBehavior.opaque,
                  child: PressFeedback.dim(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 32),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '打开材料原文',
                            style: theme.text.labelLarge.copyWith(
                              fontSize: 12.5,
                              color: colors.primary,
                            ),
                          ),
                          SizedBox(width: theme.space.xs / 2),
                          Icon(
                            FLucideIcons.arrowUpRight,
                            size: 14,
                            color: colors.primary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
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
  });

  final String text;
  final AnswerPhase? phase;
  final bool settling;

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
      child: forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.md),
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

/// 点开一张本机原图看大图；消息里的图片与学习页的原题共用这一处。
///
/// 未放大状态下支持单指上下拖拽跟手缩小并渐透背景关闭，双指捏合或双击
/// 可围绕点击点平滑缩放（1.0× ↔ 2.5×），点击空白区域同样收起。
Future<void> showImagePreview(BuildContext context, String filePath) async {
  final file = File(filePath);
  if (!await file.exists()) {
    if (!context.mounted) return;
    showToast(context, '这张原图在本机已经找不到');
    return;
  }
  if (!context.mounted) return;
  final media = MediaQuery.of(context);
  final size = media.size;
  final decodeWidth = (size.width * media.devicePixelRatio * 2).round();
  final thumbWidth = (size.width * media.devicePixelRatio).round();
  final motion = context.zhixin.motion;
  await Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: true,
      barrierLabel: '关闭图片预览',
      barrierColor: Colors.transparent,
      transitionDuration: context.motionOf(motion.emphasized),
      reverseTransitionDuration: context.motionOf(motion.standard),
      pageBuilder: (routeContext, _, _) => SpaceSwitchGuard(
        child: _ImagePreviewViewer(
          file: file,
          filePath: filePath,
          maxWidth: size.width - 24,
          maxHeight: size.height - 24,
          decodeWidth: decodeWidth,
          thumbWidth: thumbWidth,
        ),
      ),
      transitionsBuilder: (routeContext, animation, _, child) {
        if (routeContext.reduceMotion) return child;
        final reversing = animation.status == AnimationStatus.reverse;
        final fade = animation.drive(
          CurveTween(curve: reversing ? motion.exit : motion.enter),
        );
        return FadeTransition(opacity: fade, child: child);
      },
    ),
  );
}

class _ImagePreviewViewer extends StatefulWidget {
  const _ImagePreviewViewer({
    required this.file,
    required this.filePath,
    required this.maxWidth,
    required this.maxHeight,
    required this.decodeWidth,
    required this.thumbWidth,
  });

  final File file;
  final String filePath;
  final double maxWidth;
  final double maxHeight;
  final int decodeWidth;
  final int thumbWidth;

  @override
  State<_ImagePreviewViewer> createState() => _ImagePreviewViewerState();
}

class _ImagePreviewViewerState extends State<_ImagePreviewViewer>
    with TickerProviderStateMixin {
  static const double _doubleTapScale = 2.5;
  static const double _dismissDistance = 100.0;
  static const double _dismissVelocity = 700.0;

  final GlobalKey _viewerKey = GlobalKey();
  final TransformationController _transform = TransformationController();
  late final AnimationController _zoomController = AnimationController(
    vsync: this,
  )..addListener(_onZoomTick);
  late final AnimationController _resetDragController = AnimationController(
    vsync: this,
  )..addListener(_onResetDragTick);

  Animation<Matrix4>? _zoomAnimation;
  Offset _dragOffset = Offset.zero;
  Offset _resetFrom = Offset.zero;
  Offset? _doubleTapPosition;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransformChanged);
  }

  @override
  void dispose() {
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    _zoomController.dispose();
    _resetDragController.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    final next = _transform.value.getMaxScaleOnAxis() > 1.02;
    if (next != _zoomed && mounted) {
      setState(() => _zoomed = next);
    }
  }

  void _onZoomTick() {
    final animation = _zoomAnimation;
    if (animation != null) {
      _transform.value = animation.value;
    }
  }

  void _onResetDragTick() {
    final t = const ZhixinMotion().springSnappy.transform(
      _resetDragController.value,
    );
    setState(() {
      _dragOffset = Offset.lerp(_resetFrom, Offset.zero, t) ?? Offset.zero;
    });
  }

  void _handleDoubleTap() {
    _zoomController.stop();
    final target = _zoomed ? Matrix4.identity() : _zoomTargetMatrix();
    final motion = const ZhixinMotion();
    final duration = context.motionOf(motion.spring);
    if (duration == Duration.zero) {
      _transform.value = target;
      return;
    }
    _zoomAnimation = Matrix4Tween(begin: _transform.value, end: target).animate(
      CurvedAnimation(parent: _zoomController, curve: motion.springSnappy),
    );
    _zoomController
      ..duration = duration
      ..forward(from: 0);
  }

  Matrix4 _zoomTargetMatrix() {
    final box = _viewerKey.currentContext?.findRenderObject() as RenderBox?;
    final size = box?.size;
    final focal = _doubleTapPosition != null && box != null
        ? box.globalToLocal(_doubleTapPosition!)
        : (size == null
              ? Offset.zero
              : Offset(size.width / 2, size.height / 2));
    var tx = -focal.dx * (_doubleTapScale - 1);
    var ty = -focal.dy * (_doubleTapScale - 1);
    if (size != null) {
      tx = tx.clamp(-size.width * (_doubleTapScale - 1), 0.0);
      ty = ty.clamp(-size.height * (_doubleTapScale - 1), 0.0);
    }
    return Matrix4.diagonal3Values(_doubleTapScale, _doubleTapScale, 1.0)
      ..setTranslationRaw(tx, ty, 0.0);
  }

  void _onVerticalDragStart(DragStartDetails details) {
    _resetDragController.stop();
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    setState(() {
      _dragOffset += Offset(details.delta.dx * 0.45, details.delta.dy);
    });
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0.0;
    if (_dragOffset.dy.abs() >= _dismissDistance ||
        velocity.abs() >= _dismissVelocity) {
      Navigator.of(context).maybePop();
      return;
    }
    final duration = context.motionOf(const ZhixinMotion().spring);
    if (duration == Duration.zero) {
      setState(() => _dragOffset = Offset.zero);
      return;
    }
    _resetFrom = _dragOffset;
    _resetDragController
      ..duration = duration
      ..forward(from: 0);
  }

  void _onVerticalDragCancel() => _onVerticalDragEnd(DragEndDetails());

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final dragProgress = (_dragOffset.dy.abs() / 240.0).clamp(0.0, 1.0);
    final dragScale = lerpDouble(1.0, 0.78, dragProgress)!;
    final backdropAlpha = lerpDouble(0.72, 0.18, dragProgress)!;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: zhixinSystemOverlayStyle(Brightness.dark),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.of(context).maybePop(),
        onVerticalDragStart: _zoomed ? null : _onVerticalDragStart,
        onVerticalDragUpdate: _zoomed ? null : _onVerticalDragUpdate,
        onVerticalDragEnd: _zoomed ? null : _onVerticalDragEnd,
        onVerticalDragCancel: _zoomed ? null : _onVerticalDragCancel,
        child: ColoredBox(
          color: Colors.black.withValues(alpha: backdropAlpha),
          child: SafeArea(
            child: InteractiveViewer(
              key: _viewerKey,
              transformationController: _transform,
              panEnabled: _zoomed,
              minScale: 1,
              maxScale: 4,
              child: Center(
                child: Transform.translate(
                  offset: _dragOffset,
                  child: Transform.scale(
                    scale: dragScale,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {},
                      onDoubleTapDown: (details) =>
                          _doubleTapPosition = details.globalPosition,
                      onDoubleTap: _handleDoubleTap,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: widget.maxWidth,
                          maxHeight: widget.maxHeight,
                        ),
                        child: Material(
                          color: Colors.transparent,
                          borderRadius: theme.radius.card,
                          clipBehavior: Clip.antiAlias,
                          child: ZhixinHero(
                            tag: ZhixinHeroTags.image(widget.filePath),
                            child: Image.file(
                              widget.file,
                              cacheWidth: widget.decodeWidth,
                              frameBuilder:
                                  (
                                    context,
                                    child,
                                    frame,
                                    wasSynchronouslyLoaded,
                                  ) {
                                    if (wasSynchronouslyLoaded ||
                                        frame != null) {
                                      return child;
                                    }
                                    return Image.file(
                                      widget.file,
                                      cacheWidth: widget.thumbWidth,
                                    );
                                  },
                            ),
                          ),
                        ),
                      ),
                    ),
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

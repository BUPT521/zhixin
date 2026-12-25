part of 'workspace_widgets.dart';

// 就地提示的语气与说明块。

/// 就地说明的语气：失败用错误描边与警示图标，信息用卡片描边、不带图标。
enum NoticeTone { failure, info }

/// 某一段读取或操作失败、或者要停一会儿的说明：就地说明保留状态与下一步，
/// 不把整页换成一个错误。
///
/// 讨论与学习页的失败提示原先另有一份实现，图标尺寸与内边距已经分叉；现在
/// 只有这一处。需要按钮时由 [onRetry] 给，需要多个动作时由 [actions] 给。
/// 一次性的结果不进这里，见 [showToast]。
///
/// 一次说明多半是首读或操作之后才读到，插进版面时按高度展开并淡入，下面的内容
/// 跟着让位，不再整块跳一下；已经说明着的内容换一句话时不重播这段。
class InlineNotice extends StatefulWidget {
  const InlineNotice({
    super.key,
    required this.message,
    this.onRetry,
    this.retryLabel = '重试',
    this.actions = const [],
    this.margin,
    this.tone = NoticeTone.failure,
  });

  /// 传空时收起，保留组件以便同一位置的长短提示平滑过渡。
  final String? message;
  final VoidCallback? onRetry;
  final String retryLabel;
  final List<Widget> actions;

  /// 说明块外面的留白；为空时底部留一档间距。
  final EdgeInsetsGeometry? margin;

  /// 说明的语气；不改配色与图标时默认按失败处理。
  final NoticeTone tone;

  @override
  State<InlineNotice> createState() => _InlineNoticeState();
}

class _InlineNoticeState extends State<InlineNotice> {
  /// 收起期间保留上一条非空说明的内容，只让外层 ExpandReveal 收起高度与透明度，
  /// 避免内层 AnimatedSize 同时向零收缩。
  InlineNotice? _lastNonNull;

  @override
  void initState() {
    super.initState();
    if (widget.message != null) _lastNonNull = widget;
  }

  @override
  void didUpdateWidget(covariant InlineNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message != null) _lastNonNull = widget;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final visible = widget.message != null;
    final display = visible ? widget : (_lastNonNull ?? widget);
    final failed = display.tone == NoticeTone.failure;
    final text = display.message;
    final actions = display.actions;
    final onRetry = display.onRetry;
    final notice = text == null
        ? const SizedBox.shrink()
        : Padding(
            padding: display.margin ?? EdgeInsets.only(bottom: theme.space.sm),
            child: DecoratedBox(
              // 说明块底是卡片色，压在页面上已经分得出来；只有失败态保留一圈错误色
              // 描边，中性说明不画边。
              decoration: ShapeDecoration(
                color: theme.colors.card,
                shape: RoundedSuperellipseBorder(
                  borderRadius: theme.radius.card,
                  side: failed
                      ? BorderSide(
                          color: theme.colors.error.withValues(alpha: 0.4),
                        )
                      : BorderSide.none,
                ),
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  theme.space.md,
                  theme.space.md,
                  theme.space.sm,
                  actions.isEmpty ? theme.space.sm : theme.space.md,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (failed) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(
                              FLucideIcons.circleAlert,
                              size: 18,
                              color: theme.colors.error,
                            ),
                          ),
                          SizedBox(width: theme.space.sm),
                        ],
                        Expanded(
                          child: Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: theme.space.xs,
                            children: [
                              Semantics(
                                liveRegion: failed && visible,
                                child: Text(text, style: theme.text.bodyMedium),
                              ),
                              if (onRetry != null)
                                forui.FButton(
                                  variant: forui.FButtonVariant.ghost,
                                  size: forui.FButtonSizeVariant.sm,
                                  mainAxisSize: MainAxisSize.min,
                                  onPress: onRetry,
                                  child: Text(display.retryLabel),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (actions.isNotEmpty)
                      Padding(
                        padding: EdgeInsets.only(top: theme.space.xs),
                        child: Wrap(
                          spacing: theme.space.sm,
                          runSpacing: theme.space.xs,
                          children: actions,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
    // 首次出现与收起由 ExpandReveal 控制，内层只处理已显示的说明换行。
    return ExpandReveal(
      visible: visible,
      animateOnInit: true,
      child: AnimatedSize(
        alignment: AlignmentDirectional.topStart,
        duration: context.motionOf(theme.motion.standard),
        curve: theme.motion.move,
        child: notice,
      ),
    );
  }
}

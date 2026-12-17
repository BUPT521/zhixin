part of 'workspace_widgets.dart';

// 状态标签与标签行。

/// 状态标签的语气：主色表示进行中或可继续，留意色表示草稿与优先，
/// 中性表示类别与归属，暗淡表示已结束或已取消。
enum TagTone { accent, attention, neutral, muted }

/// 一枚只表示状态的小标签，不接收点击；颜色只表达状态，不表达程度。
class StatusTag extends StatelessWidget {
  const StatusTag(
    this.label, {
    super.key,
    this.tone = TagTone.neutral,
    this.icon,
    this.animated = true,
  });
  final String label;
  final TagTone tone;
  final IconData? icon;

  /// 标签文字会不会变化；不会变化时直接画文字，不挂切换动画的层。
  final bool animated;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final (background, foreground) = switch (tone) {
      TagTone.accent => (colors.primarySoft, colors.primary),
      TagTone.attention => (
        colors.attentionContainer,
        colors.onAttentionContainer,
      ),
      TagTone.neutral => (colors.surfaceContainerHigh, colors.onSurface),
      TagTone.muted => (Colors.transparent, colors.onSurfaceVariant),
    };
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: background,
        shape: RoundedSuperellipseBorder(
          borderRadius: theme.radius.tag,
          side: tone == TagTone.muted
              ? BorderSide(color: colors.outlineVariant)
              : BorderSide.none,
        ),
      ),
      child: Padding(
        // 竖向 2 是标签与文字之间的光学微调，横向取 space.sm。
        padding: EdgeInsets.symmetric(horizontal: theme.space.sm, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: foreground),
              SizedBox(width: theme.space.xs),
            ],
            Flexible(
              // 标签在同步状态、进度与作答状态之间换说法，宽度与文字一起过渡；
              // 同一段文字反复重建时不播动画。
              child: animated
                  ? AnimatedLabel(
                      label,
                      maxLines: 1,
                      style: theme.text.labelMedium.copyWith(color: foreground),
                    )
                  : Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.labelMedium.copyWith(color: foreground),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一行状态标签，放不下时换行。
class TagRow extends StatelessWidget {
  const TagRow({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: context.zhixin.space.tight,
    runSpacing: context.zhixin.space.xs,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: children,
  );
}

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_glass.dart';

/// 首页的一张气泡卡：浅色下是带极轻投影的白卡，深色下靠与纯黑画布的明度差分开。
///
/// 问候气泡、待办卡、继续入口卡与起步建议卡共用这一种外框，圆角取
/// [ZhixinRadius.feature]，读起来是一段话而不是一张表；卡片宽度铺满版心，不做
/// 右侧留空的聊天气泡形状。
class NowBubble extends StatelessWidget {
  const NowBubble({super.key, required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = context.isLight;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: theme.colors.card,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.feature),
        // 浅色下与 GroupCard 一样带一层 3% 正文色、10 模糊的极轻投影；深色不画
        // 投影也不画描边，靠卡片与纯黑底的明度差分开。
        shadows: light
            ? [
                BoxShadow(
                  color: theme.colors.onSurface.withValues(alpha: 0.03),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Padding(
        padding:
            padding ??
            EdgeInsets.symmetric(
              horizontal: theme.space.lg,
              vertical: theme.space.md,
            ),
        child: child,
      ),
    );
  }
}

/// 气泡卡的第一行：左边一句引导语，右端可以放一个文字入口。
class NowBubbleHeading extends StatelessWidget {
  const NowBubbleHeading({super.key, required this.text, this.action});

  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: theme.text.bodyMedium.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ),
        ?action,
      ],
    );
  }
}

/// 引导语右端的文字入口：只有主色文字，不画按钮，可点区域仍在 32 高以上。
class NowBubbleLink extends StatelessWidget {
  const NowBubbleLink({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final color = onPressed == null
        ? theme.colors.onSurfaceVariant
        : theme.colors.primary;
    return forui.FTappable.static(
      onPress: onPressed,
      behavior: HitTestBehavior.opaque,
      child: PressFeedback.dim(
        enabled: onPressed != null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 32),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: theme.space.xs),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                style: theme.text.labelLarge.copyWith(
                  fontSize: 12.5,
                  color: color,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 气泡卡里的一组建议行：整组套一个描边框，行与行之间用发丝线分隔。
///
/// 一行一个描边框会多出三倍的高度；连成一组也更接近记录、材料这些列表的容器
/// 规则。分隔线从标题文字起排，让开行首图标。
class NowSuggestionGroup extends StatelessWidget {
  const NowSuggestionGroup({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final rows = <Widget>[];
    for (var index = 0; index < children.length; index++) {
      if (index > 0) {
        rows.add(
          HairlineDivider(
            indent: LeadingIcon.indent(theme),
            color: theme.colors.outlineVariant,
          ),
        );
      }
      rows.add(children[index]);
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(
          borderRadius: theme.radius.card,
          side: BorderSide(color: theme.colors.outlineVariant),
        ),
      ),
      child: ClipRSuperellipse(
        borderRadius: theme.radius.card,
        child: Column(mainAxisSize: MainAxisSize.min, children: rows),
      ),
    );
  }
}

/// 一条固定建议：浅底方块里的类型图标、标题与一行说明，行尾箭头，整行可点。
class NowSuggestionTile extends StatelessWidget {
  const NowSuggestionTile({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    required this.onPressed,
    this.tone = TagTone.accent,
    this.suffix,
  });

  final IconData icon;
  final String title;
  final String description;
  final VoidCallback? onPressed;
  final TagTone tone;

  /// 行尾控件的替代；为空时用箭头。
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.colors.onSurfaceVariant;
    return PressFeedback.tint(
      enabled: onPressed != null,
      suppressible: true,
      color: theme.colors.pressed,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          onTap: onPressed,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: theme.space.lg,
              vertical: theme.space.md,
            ),
            child: Row(
              children: [
                LeadingIcon(icon, tone: tone),
                SizedBox(width: theme.space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.text.bodyLarge,
                      ),
                      SizedBox(height: theme.space.xs),
                      Text(
                        description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.text.bodySmall.copyWith(color: muted),
                      ),
                    ],
                  ),
                ),
                SizedBox(width: theme.space.sm),
                suffix ??
                    Icon(FLucideIcons.chevronRight, size: 16, color: muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 继续入口的一行：类型图标、标题、时间、状态标签与继续位置，行尾箭头或播放入口。
///
/// 内容与列表卡片里的继续行一致，只是换成气泡卡里建议行的排版：时间靠右、标签
/// 与继续位置并在第二行，放不下时换行。
class NowContinueTile extends StatelessWidget {
  const NowContinueTile({
    super.key,
    required this.icon,
    required this.title,
    required this.tags,
    required this.clue,
    required this.onPressed,
    this.tone = TagTone.accent,
    this.time,
    this.resume = false,
    this.heroTag,
  });

  final IconData icon;
  final TagTone tone;
  final String title;
  final List<Widget> tags;
  final String clue;
  final String? time;

  /// 未提交草稿：行尾换成留意色的播放图标，点按直接回到作答。
  final bool resume;
  final Object? heroTag;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final titleStyle = theme.text.bodyLarge;
    return PressFeedback.tint(
      enabled: true,
      suppressible: true,
      color: theme.colors.pressed,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          onTap: onPressed,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: theme.space.lg,
              vertical: theme.space.md,
            ),
            child: Row(
              children: [
                LeadingIcon(icon, tone: tone),
                SizedBox(width: theme.space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (heroTag == null)
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: titleStyle,
                        )
                      else
                        ZhixinHero(
                          tag: heroTag!,
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: titleStyle,
                          ),
                        ),
                      SizedBox(height: theme.space.xs),
                      // 时间与标签、继续位置排在同一行：时间长短随日期变化，
                      // 放在标题右侧会把标题挤成零宽，这里交给 Wrap 换行。
                      Wrap(
                        spacing: theme.space.tight,
                        runSpacing: theme.space.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (time != null) Text(time!, style: muted),
                          ...tags,
                          Text(
                            clue,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: muted,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                SizedBox(width: theme.space.sm),
                Icon(
                  resume ? FLucideIcons.play : FLucideIcons.chevronRight,
                  size: 16,
                  color: resume
                      ? theme.colors.attention
                      : theme.colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 待办一行：比普通建议行重一档，主色浅底、不描边，首屏最该做的事一眼看得到。
///
/// 整张卡只有这一颗实心主色按钮；有原题或材料页的事项主按钮写“开始学习”，只有
/// 说明的事项写“查看事项”，右边不再重复同一件事。
class NowPendingTile extends StatelessWidget {
  const NowPendingTile({
    super.key,
    required this.label,
    required this.title,
    required this.canOpen,
    required this.onPrimary,
    required this.onDetail,
    this.note,
  });

  /// 第一行：状态、截止日期与预计用时，日期只写自然日。
  final String label;
  final String title;
  final String? note;
  final bool canOpen;
  final VoidCallback onPrimary;
  final VoidCallback onDetail;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final text = note?.trim();
    final primaryAction = forui.FButton(
      variant: forui.FButtonVariant.primary,
      mainAxisSize: MainAxisSize.max,
      onPress: canOpen ? onPrimary : onDetail,
      prefix: Icon(canOpen ? FLucideIcons.play : FLucideIcons.calendarClock),
      child: Text(canOpen ? '开始学习' : '查看事项'),
    );
    final secondaryAction = canOpen
        ? forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: onDetail,
            child: const Text('查看事项'),
          )
        : null;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: theme.colors.primarySoft,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.card),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: theme.space.lg,
          vertical: theme.space.md,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(FLucideIcons.clock, size: 16, color: theme.colors.primary),
                SizedBox(width: theme.space.tight),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.text.labelLarge.copyWith(
                      color: theme.colors.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: theme.space.sm),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.text.titleMedium,
            ),
            if (text != null && text.isNotEmpty) ...[
              SizedBox(height: theme.space.tight),
              Text(
                '说明：$text',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ],
            SizedBox(height: theme.space.lg),
            Row(
              children: [
                Expanded(child: primaryAction),
                if (secondaryAction != null) ...[
                  SizedBox(width: theme.space.sm),
                  secondaryAction,
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 顶栏中间的人格胶囊：头像加名字，点开人格页。
///
/// 没有启用人格、人格插件停用或清单读不出来时，名字写“知新”、头像用启动图的
/// 幼苗；自定义人格取名字第一个字。胶囊跟着主题色变，不另配一套颜色。
class NowPersonaCapsule extends StatelessWidget {
  const NowPersonaCapsule({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.sprout = false,
  });

  final String label;
  final VoidCallback onPressed;

  /// 内置人格的图标；自定义人格为空，改用名字第一个字。
  final IconData? icon;

  /// 没有启用人格：头像画启动图那株幼苗。
  final bool sprout;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final avatar = Container(
      width: 28,
      height: 28,
      decoration: ShapeDecoration(
        color: colors.primaryContainer,
        shape: const CircleBorder(),
      ),
      child: Center(
        child: sprout
            ? const ZhixinMark(size: 18)
            : icon != null
            ? Icon(icon, size: 16, color: colors.onPrimaryContainer)
            : Text(
                label.isEmpty ? '知' : label.substring(0, 1),
                style: theme.text.labelLarge.copyWith(
                  color: colors.onPrimaryContainer,
                ),
              ),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: forui.FTappable.static(
        onPress: onPressed,
        behavior: HitTestBehavior.opaque,
        child: PressFeedback.scale(
          scale: 0.97,
          child: ZhixinLiquidGlass(
            subtleShadow: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  avatar,
                  SizedBox(width: theme.space.sm),
                  // 名字超过 8 个字截断；这里再给一档宽度上限，放大文字时胶囊不会
                  // 撑满顶栏、把两侧按钮挤出去。
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 110),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.bodyMedium,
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

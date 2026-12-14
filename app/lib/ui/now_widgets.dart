import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'companion_badge.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_glass.dart';
import 'zhixin_header.dart';

/// 首页的一张气泡卡：白底、大圆角与一层柔和投影，像一轮对话里的消息块。
///
/// 问候气泡、待办卡、继续入口卡与起步建议卡共用这一种外框，圆角取
/// [ZhixinRadius.feature]，读起来是一段话而不是一张表；卡片宽度铺满版心，不做
/// 右侧留空的聊天气泡形状。深色下靠卡片与纯黑画布的明度差分开。
class NowBubble extends StatelessWidget {
  const NowBubble({
    super.key,
    required this.child,
    this.padding,
    this.highlight = false,
  });

  final bool highlight;

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = context.isLight;
    final tinted = highlight && !MediaQuery.highContrastOf(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: tinted ? null : theme.colors.card,
        gradient: tinted
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                stops: const [0.0, 0.68, 1.0],
                colors: [
                  Color.alphaBlend(
                    theme.colors.primary.withValues(alpha: light ? 0.12 : 0.18),
                    theme.colors.card,
                  ),
                  Color.alphaBlend(
                    theme.colors.primary.withValues(alpha: light ? 0.03 : 0.06),
                    theme.colors.card,
                  ),
                  theme.colors.card,
                ],
              )
            : null,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.feature),
        // 投影只把卡片从页面底色上托起一档；深色下不画，靠卡片明度与黑色底分开。
        shadows: light
            ? [
                BoxShadow(
                  color: theme.colors.onSurface.withValues(alpha: 0.05),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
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
            style: theme.text.titleSmall.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colors.onSurface,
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

/// 气泡卡里的一组建议行：每行一块独立的描边圆角面，行与行之间留一档间距。
///
/// 参考图把每个入口画成一张浅框卡片，整组连成一张表会让首页读起来像设置页；
/// 分开之后每一行的图标、标题与说明各自成块，按下的范围也按行分开。
class NowSuggestionGroup extends StatelessWidget {
  const NowSuggestionGroup({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var index = 0; index < children.length; index++)
          Padding(
            padding: EdgeInsets.only(
              bottom: index == children.length - 1 ? 0 : theme.space.sm,
            ),
            child: children[index],
          ),
      ],
    );
  }
}

/// 建议行与继续行的共同外框：白底、细描边、圆角按列表卡片一档。
///
/// 描边让行从外层白卡上分出来，行内不再铺浅色底；按下时的底色仍由调用方放在
/// 这一层里面，裁切之后不会溢出圆角。
class _NowRowSurface extends StatelessWidget {
  const _NowRowSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: theme.colors.card,
        shape: RoundedSuperellipseBorder(
          borderRadius: theme.radius.card,
          side: BorderSide(color: theme.colors.outlineVariant),
        ),
      ),
      child: ClipRSuperellipse(borderRadius: theme.radius.card, child: child),
    );
  }
}

/// 一条固定建议：浅底方块里的类型图标、标题与一行说明，整行可点。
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

  /// 行尾控件；为空时行尾不画箭头，整行仍然可以点。
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.colors.onSurfaceVariant;
    final suffix = this.suffix;
    return _NowRowSurface(
      child: PressFeedback.tint(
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
                horizontal: theme.space.md,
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
                  if (suffix != null) ...[
                    SizedBox(width: theme.space.sm),
                    suffix,
                  ],
                ],
              ),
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
    return _NowRowSurface(
      child: PressFeedback.tint(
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
                horizontal: theme.space.md,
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

/// 首页顶栏：左边新建、右边搜索，两枚入口都是 44 见的圆形液态玻璃按钮。
///
/// 顶栏的两枚入口与人格头像共用一条水平中线，头像上方留出光环的位置。
class NowHeader extends StatelessWidget {
  const NowHeader({super.key, required this.onNew, required this.onSearch});

  final VoidCallback? onNew;
  final VoidCallback onSearch;

  /// 入口的边长；人格头像比它大一档，两者中心线对齐。
  static const double actionSize = 44;

  /// 顶栏上边距：与首页内容的顶部留白一起决定两枚入口和头像的中心线。
  static const double avatarTop = 8;
  static const double avatarSize = 56;
  static const double topPadding = avatarTop + (avatarSize - actionSize) / 2;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final scrollProgress = ZhixinHeaderScrollScope.maybeOf(context);
    final bar = SafeArea(
      bottom: false,
      child: PageWidth(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            theme.space.page,
            topPadding,
            theme.space.page,
            0,
          ),
          child: SizedBox(
            height: actionSize,
            child: Stack(
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _NowCircleAction(
                    key: const ValueKey('now-new-discussion'),
                    tooltip: '新建',
                    icon: FLucideIcons.squarePen,
                    onPressed: onNew,
                  ),
                ),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: _NowCircleAction(
                    key: const ValueKey('now-search'),
                    tooltip: '搜索',
                    icon: FLucideIcons.search,
                    onPressed: onSearch,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (scrollProgress == null) return bar;
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: HeaderScrollFeather(
              progress: scrollProgress,
              surface: theme.colors.surface,
              light: context.isLight,
              reduceTransparency: context.reduceTransparency,
            ),
          ),
        ),
        bar,
      ],
    );
  }
}

/// 顶栏的一枚圆形液态玻璃动作；按下时只缩到 0.95，不再换底色。
///
/// 形状、玻璃与投影都交给 [ZhixinLiquidGlass]：圆角取边长的一半，首页和讨论页的
/// 顶栏按钮因此是同一种圆形，也与人格头像同一种形状。系统开“减少透明度”或“高对比度”
/// 时由玻璃自己退回实色面。
class _NowCircleAction extends StatelessWidget {
  const _NowCircleAction({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      excludeSemantics: true,
      child: PressFeedback.scale(
        scale: 0.95,
        enabled: onPressed != null,
        child: SizedBox(
          width: NowHeader.actionSize,
          height: NowHeader.actionSize,
          child: ZhixinLiquidGlass(
            subtleShadow: true,
            borderRadius: BorderRadius.circular(NowHeader.actionSize / 2),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                customBorder: const CircleBorder(),
                splashFactory: NoSplash.splashFactory,
                highlightColor: Colors.transparent,
                onTap: onPressed,
                child: Center(
                  child: Icon(
                    icon,
                    size: 20,
                    color: onPressed == null
                        ? theme.colors.onSurfaceVariant
                        : theme.colors.onSurface,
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

/// 首页的人格介绍：一枚带头像的大圆与下面的名字胶囊，点开人格页。
///
/// 没有启用人格、人格插件停用或清单读不出来时，名字写“知新”、头像用启动图的
/// 幼苗，幼苗与内置人格的图标同取 `onPrimaryContainer`；自定义人格取名字第一个字。
/// 头像与名字都跟着主题色变，不另配一套颜色。
class NowPersonaIntro extends StatelessWidget {
  const NowPersonaIntro({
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
    final light = context.isLight;
    final glyphKey = ValueKey((
      sprout,
      icon,
      label.isEmpty ? '知' : label.substring(0, 1),
    ));
    final glyph = sprout
        ? ZhixinMark(key: glyphKey, size: 28, ink: colors.onPrimaryContainer)
        : icon != null
        ? Icon(icon, key: glyphKey, size: 26, color: colors.onPrimaryContainer)
        : Text(
            label.isEmpty ? '知' : label.substring(0, 1),
            key: glyphKey,
            style: theme.text.titleLarge.copyWith(
              color: colors.onPrimaryContainer,
            ),
          );
    final avatar = Container(
      key: const ValueKey('now-persona-avatar'),
      width: NowHeader.avatarSize,
      height: NowHeader.avatarSize,
      padding: const EdgeInsets.all(3),
      decoration: ShapeDecoration(
        color: colors.card,
        shape: const CircleBorder(),
        shadows: light
            ? [
                BoxShadow(
                  color: colors.onSurface.withValues(alpha: 0.08),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: Container(
        decoration: ShapeDecoration(
          color: colors.primaryContainer,
          shape: const CircleBorder(),
        ),
        child: Center(
          child: AnimatedSwitcher(
            duration: context.motionOf(theme.motion.standard),
            switchInCurve: theme.motion.enter,
            switchOutCurve: theme.motion.exit,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.86, end: 1.0).animate(animation),
                child: child,
              ),
            ),
            child: glyph,
          ),
        ),
      ),
    );
    return forui.FTappable.static(
      onPress: onPressed,
      behavior: HitTestBehavior.opaque,
      child: PressFeedback.scale(
        scale: 0.97,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CompanionBadge(child: avatar),
            SizedBox(height: theme.space.sm + 2),
            DecoratedBox(
              decoration: ShapeDecoration(
                color: colors.card,
                shape: RoundedSuperellipseBorder(
                  borderRadius: theme.radius.pill,
                ),
                shadows: light
                    ? [
                        BoxShadow(
                          color: colors.onSurface.withValues(alpha: 0.05),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: theme.space.lg,
                  vertical: theme.space.xs,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: AnimatedLabel(
                    label,
                    maxLines: 1,
                    style: theme.text.bodyMedium.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

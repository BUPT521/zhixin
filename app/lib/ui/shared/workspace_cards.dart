part of 'workspace_widgets.dart';

// 区块标题、文字动作、行首图标、卡片/分组与分隔线。

/// 一节内容的标题：左侧标题与一句说明，右侧可放一个文字动作。
///
/// [first] 为真时去掉上方留白，用在页面第一节。说明只写这一节为什么这样
/// 排或怎么用，读者一看就懂的就不写。
class SectionHeading extends StatelessWidget {
  const SectionHeading({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
    this.first = false,
  });
  final String title;
  final String? subtitle;
  final Widget? action;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.only(
        top: first ? 0 : theme.space.sectionTop,
        // 带文字动作时标题贴近下面所属的卡片，没有动作时按普通节标题留白。
        bottom: action == null ? theme.space.sm : theme.space.xs,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: theme.text.labelLarge.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                ),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      subtitle!,
                      style: theme.text.bodySmall.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

/// 区块标题右侧的文字动作：只有主色文字（可带小图标），不画按钮。
///
/// 可点区域高 [height]，比 44 的按钮矮一截，一行标题不再被动作撑高；两侧各外扩
/// 半个内边距，可点在 44 见方以内，而文字与标题栏动作的图标、版心右边界对齐。
class SectionLink extends StatelessWidget {
  const SectionLink({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  static const double height = 40;
  static const double _hitPadding = 10;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final color = onPressed == null
        ? theme.colors.onSurfaceVariant
        : theme.colors.primary;
    return Transform.translate(
      offset: const Offset(_hitPadding, 0),
      child: forui.FTappable.static(
        onPress: onPressed,
        behavior: HitTestBehavior.opaque,
        // 文字动作按下压暗一档：缩放会让一行标题的排版权重跟着抖。
        child: PressFeedback.dim(
          enabled: onPressed != null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: height),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _hitPadding),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 16, color: color),
                    SizedBox(width: theme.space.xs),
                  ],
                  Text(
                    label,
                    style: theme.text.labelCompact.copyWith(
                      fontWeight: FontWeight.w600,
                      color: color,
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

/// 列表卡片左侧的类型图标：浅底方块里放图标，进行中的用主色，已结束的暗淡。
class LeadingIcon extends StatelessWidget {
  const LeadingIcon(
    this.icon, {
    super.key,
    this.tone = TagTone.accent,
    this.size = defaultSize,
  });

  /// 列表卡片左侧类型图标的默认边长；[GroupCard.dividerIndent] 按它让开图标。
  static const double defaultSize = 36;

  /// 行首放这个图标时，[GroupCard.dividerIndent] 应让开的宽度。
  ///
  /// 分隔线从标题文字起排：行内边距、图标边长与图标后的间距都由这里算一次，
  /// 各页不再各写一遍加法；换成非默认边长的图标时由 [size] 给出实际值。
  static double indent(ZhixinTheme theme, {double size = defaultSize}) =>
      _rowIndent(theme, size);

  /// [indent] 的上下文版本：只有页面拿到 `BuildContext` 时用。
  static double indentOf(BuildContext context, {double size = defaultSize}) =>
      indent(context.zhixin, size: size);

  final IconData icon;
  final TagTone tone;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final (background, foreground) = switch (tone) {
      TagTone.accent => (colors.primaryContainer, colors.onPrimaryContainer),
      TagTone.attention => (
        colors.attentionContainer,
        colors.onAttentionContainer,
      ),
      TagTone.neutral => (colors.surfaceContainerHigh, colors.onSurface),
      TagTone.muted => (colors.surfaceContainerHigh, colors.onSurfaceVariant),
    };
    return Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        color: background,
        shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
      ),
      child: Icon(icon, size: 20, color: foreground),
    );
  }
}

/// 分组卡片的分隔线让开行首内容时的宽度：行内边距 + 行首宽度 + 图标后的间距。
///
/// 行首是 [GroupRow] 的单色图标或 [LeadingIcon] 的方块，两者共用这一条加法，
/// 分隔线从标题文字起排。
double _rowIndent(ZhixinTheme theme, double leading) =>
    theme.space.lg + leading + theme.space.md;

/// 分组行与浮层菜单行共用的内边距：没有说明时上下各留 14，有说明时取 `space.md`。
///
/// 两种行在视觉上属于同一套，内边距原先各写一份；这里只写一次，两处换一行
/// 说明或改一档留白时一起变。
EdgeInsetsGeometry _rowPadding(
  ZhixinTheme theme, {
  required bool hasSubtitle,
}) => EdgeInsets.symmetric(
  horizontal: theme.space.lg,
  vertical: hasSubtitle ? theme.space.md : 14,
);

/// 一组同类入口：共用一张卡片，行与行之间用极细分隔线，行本身不再各带边框。
///
/// 外壳取 [ZhixinTheme.cardDecoration]，只有填充与圆角，深浅两套都不画外框与投影。
/// 列表页的整段列表也收进这一层：行用 [GroupRow] 或自绘的整行控件，行间不再留
/// 间距，记录、材料、安排、记忆与查找结果的列表因此和其它分组入口是同一种容器。
class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.children, this.dividerIndent});

  final List<Widget> children;

  /// 分隔线左侧让开的宽度；为空时按 [GroupRow] 的单色图标计算。
  ///
  /// 行首换成 [LeadingIcon] 这类更大的图标时由调用方给出实际宽度，分隔线从标题
  /// 文字起排。
  final double? dividerIndent;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final rows = <Widget>[];
    // 只按已经显示的行算分隔线：收起的 [GroupReveal] 不占位置，也不在上下留下
    // 一条没有内容可分的线。
    var shown = 0;
    for (final child in children) {
      if (child is GroupReveal) {
        rows.add(
          ExpandReveal(
            visible: child.visible,
            child: Column(
              children: [
                if (shown > 0)
                  HairlineDivider(
                    indent:
                        dividerIndent ?? _rowIndent(theme, GroupRow.iconSize),
                    color: theme.colors.outlineVariant,
                  ),
                child.child,
              ],
            ),
          ),
        );
        if (child.visible) shown++;
        continue;
      }
      if (shown > 0) {
        // 分隔线从标题文字起排：让开左侧图标与图标后的间距。
        rows.add(
          HairlineDivider(
            indent: dividerIndent ?? _rowIndent(theme, GroupRow.iconSize),
            color: theme.colors.outlineVariant,
          ),
        );
      }
      rows.add(child);
      shown++;
    }
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: theme.cardDecoration,
        child: ClipRSuperellipse(
          borderRadius: theme.radius.card,
          // 卡片只按行数取高：放进面板的 Flexible 或页面的 Column 时，
          // 铺满剩余高度会把两行的抽屉撑到整屏，下面留一大片空白。
          child: Column(mainAxisSize: MainAxisSize.min, children: rows),
        ),
      ),
    );
  }
}

/// 分组卡片里等数据回来才出现的一行：出现时按高度展开，收起时连同上方的分隔线
/// 一起收掉，下面的行不会多出一条线。
///
/// 给 [GroupCard.children] 直接写 `if (条件) GroupRow(...)` 时，整行是一次插进去
/// 的，卡片高度跟着一下变化，下面的行会跳一下；套一层 [GroupReveal] 之后，
/// [GroupCard] 只在它显示着的时候画分隔线。
class GroupReveal extends StatelessWidget {
  const GroupReveal({super.key, required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ExpandReveal(visible: visible, child: child);
}

/// 分组卡片的按行切片，供 `ListView.builder` 或 `SliverList.builder` 在长列表中按视口
/// 懒加载构建各行，同时保持与整张 [GroupCard] 一致的圆角与分隔线。
class GroupCardSlice extends StatelessWidget {
  const GroupCardSlice({
    super.key,
    required this.index,
    required this.count,
    required this.child,
    this.dividerIndent,
  });

  final int index;
  final int count;
  final Widget child;
  final double? dividerIndent;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final isFirst = index == 0;
    final isLast = index == count - 1;
    final body = isFirst
        ? child
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HairlineDivider(
                indent: dividerIndent ?? _rowIndent(theme, GroupRow.iconSize),
                color: theme.colors.outlineVariant,
              ),
              child,
            ],
          );

    if (isFirst && isLast) {
      return DecoratedBox(
        decoration: theme.cardDecoration,
        child: ClipRSuperellipse(borderRadius: theme.radius.card, child: body),
      );
    }

    final clipRadius = isFirst
        ? BorderRadius.only(
            topLeft: theme.radius.card.topLeft,
            topRight: theme.radius.card.topRight,
          )
        : isLast
        ? BorderRadius.only(
            bottomLeft: theme.radius.card.bottomLeft,
            bottomRight: theme.radius.card.bottomRight,
          )
        : BorderRadius.zero;

    final painted = CustomPaint(
      painter: _GroupCardSlicePainter(
        isFirst: isFirst,
        isLast: isLast,
        cardColor: theme.colors.card,
        borderRadius: theme.radius.card,
        textDirection: Directionality.of(context),
      ),
      child: isFirst || isLast
          ? ClipRSuperellipse(borderRadius: clipRadius, child: body)
          : body,
    );
    return painted;
  }
}

/// 分组卡片的惰性 Sliver 版本：只构建当前视口可见行，视觉与 [GroupCard] 一致。
class SliverGroupCard extends StatelessWidget {
  const SliverGroupCard({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.dividerIndent,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double? dividerIndent;

  @override
  Widget build(BuildContext context) {
    if (itemCount <= 0) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return SliverList.builder(
      itemCount: itemCount,
      itemBuilder: (context, index) => GroupCardSlice(
        index: index,
        count: itemCount,
        dividerIndent: dividerIndent,
        child: itemBuilder(context, index),
      ),
    );
  }
}

class _GroupCardSlicePainter extends CustomPainter {
  const _GroupCardSlicePainter({
    required this.isFirst,
    required this.isLast,
    required this.cardColor,
    required this.borderRadius,
    required this.textDirection,
  });

  final bool isFirst;
  final bool isLast;
  final Color cardColor;
  final BorderRadius borderRadius;
  final TextDirection textDirection;

  static const double _seamPad = 24.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final fillPaint = Paint()..color = cardColor;
    // 切片只填卡片底色，不画外框：首尾两行按圆角裁出上沿或下沿，中间各行是
    // 矩形。行与行之间由每行上方的发丝线分开，相邻两片的填充色相接，看不出接缝。
    if (!isFirst && !isLast) {
      canvas.drawRect(Offset.zero & size, fillPaint);
      return;
    }

    final clipRect = Rect.fromLTRB(0, 0, size.width, size.height);
    final extendedRect = Rect.fromLTRB(
      0,
      isFirst ? 0 : -_seamPad,
      size.width,
      isLast ? size.height : size.height + _seamPad,
    );
    final rse = borderRadius
        .resolve(textDirection)
        .toRSuperellipse(extendedRect);
    canvas.save();
    canvas.clipRect(clipRect);
    canvas.drawRSuperellipse(rse, fillPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _GroupCardSlicePainter oldDelegate) =>
      oldDelegate.isFirst != isFirst ||
      oldDelegate.isLast != isLast ||
      oldDelegate.cardColor != cardColor ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection;
}

/// 分组里的一行入口：单色图标、标题、可选说明或右侧摘要值，行尾箭头，整行可点。
///
/// 行首图标与行尾箭头都可以省略：浮层里的菜单项只有文字和对勾，步骤预览这类
/// 只读行没有可点动作，两者都不该留下一个空的图标位或箭头位。
class GroupRow extends StatelessWidget {
  const GroupRow({
    super.key,
    this.icon,
    this.leading,
    required this.title,
    this.titleWidget,
    this.subtitle,
    this.subtitleWidget,
    this.trailingText,
    this.wrapTrailingText = false,
    required this.onPress,
    this.suffix,
    this.destructive = false,
    this.mutedWhenDisabled = true,
    this.iconColor,
    this.chevron = true,
  });

  /// 单色小图标；与 [leading] 二选一，给了 [leading] 时忽略这一个，都不给时
  /// 标题从行首起排。
  final IconData? icon;

  /// 自绘的行首控件，例如浅底方块里的 [LeadingIcon]；比 [icon] 大，需要时由
  /// 调用方给出。
  final Widget? leading;

  final String title;

  /// 标题的替代控件，例如只给标题套共享元素转场时传 `ZhixinHero(child: Text(...))`；
  /// 文字样式由这一行统一给出，控件里的 `Text` 不必再写一份。
  final Widget? titleWidget;
  final String? subtitle;

  /// 说明的替代控件，例如状态标签与摘要行；文字样式由这一行统一给出。
  final Widget? subtitleWidget;

  /// 行尾箭头左侧的简短状态值，例如版本号或数量。
  final String? trailingText;

  /// 标题与状态放不下时，状态另起一行，与标题左对齐。
  final bool wrapTrailingText;

  /// 为空时整行不可点，标题改用次要文字色。
  final VoidCallback? onPress;

  /// 行尾控件的替代；为空时用箭头。
  final Widget? suffix;

  /// 危险操作：图标与标题改用错误色。
  final bool destructive;

  /// 不可点时标题是否改用次要文字色；默认改用。
  ///
  /// 这一行本来就没有主点按、只靠行尾菜单或左右滑动操作时传假，标题保持正文色；
  /// 因为正忙而暂时不可点的行仍用默认值，看得出当前点不了。
  final bool mutedWhenDisabled;

  /// 图标颜色；为空时用次要文字色，需要按状态着色时由调用方给出。
  final Color? iconColor;

  /// 行尾是否画箭头；带 [suffix] 时以 [suffix] 为准，这一项被忽略。
  final bool chevron;

  /// 行首单色图标的边长；[GroupCard.dividerIndent] 按它让开图标。
  static const double iconSize = 20;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.colors.onSurfaceVariant;
    final titleColor = destructive
        ? theme.colors.error
        : onPress == null && mutedWhenDisabled
        ? muted
        : null;
    final leadingWidget =
        leading ??
        (icon == null
            ? null
            : Icon(
                icon,
                size: iconSize,
                color: destructive ? theme.colors.error : iconColor ?? muted,
              ));
    final subtitleContent =
        subtitleWidget ??
        (subtitle == null
            ? null
            : Text(
                subtitle!,
                style: theme.text.bodySmall.copyWith(color: muted),
              ));
    final textColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (titleWidget case final titleWidget?)
          DefaultTextStyle.merge(
            style: theme.text.bodyLarge.copyWith(color: titleColor),
            child: titleWidget,
          )
        else
          Text(title, style: theme.text.bodyLarge.copyWith(color: titleColor)),
        if (subtitleContent != null) ...[
          SizedBox(height: theme.space.xs),
          DefaultTextStyle.merge(
            style: theme.text.bodySmall.copyWith(color: muted),
            child: subtitleContent,
          ),
        ],
      ],
    );
    return PressFeedback.tint(
      enabled: onPress != null,
      suppressible: true,
      color: theme.colors.pressed,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          onTap: onPress,
          child: Padding(
            padding: _rowPadding(theme, hasSubtitle: subtitleContent != null),
            child: Row(
              children: [
                if (leadingWidget != null) ...[
                  leadingWidget,
                  SizedBox(width: theme.space.md),
                ],
                if (trailingText case final value?
                    when value.isNotEmpty && wrapTrailingText)
                  Expanded(
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: theme.space.sm,
                      runSpacing: theme.space.xs,
                      children: [
                        textColumn,
                        Text(
                          value,
                          style: theme.text.bodySmall.copyWith(color: muted),
                        ),
                      ],
                    ),
                  )
                else if (trailingText case final value? when value.isNotEmpty)
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) => Row(
                        children: [
                          Expanded(child: textColumn),
                          SizedBox(width: theme.space.sm),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: constraints.maxWidth * 0.45,
                            ),
                            child: Text(
                              value,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.end,
                              style: theme.text.bodySmall.copyWith(
                                color: muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  Expanded(child: textColumn),
                if (suffix case final suffix?) ...[
                  SizedBox(width: theme.space.sm),
                  suffix is forui.FButton
                      ? SuppressRowHighlight(
                          enabled: suffix.onPress != null,
                          child: suffix,
                        )
                      : suffix,
                ] else if (chevron) ...[
                  SizedBox(width: theme.space.sm),
                  Icon(FLucideIcons.chevronRight, size: 16, color: muted),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 浮层菜单里的一行：排版与 [GroupRow] 相同，点按、焦点与键盘操作仍交给
/// Forui 的菜单项承担，因为浮层的分组、焦点域与关闭都由 [forui.FTileGroup]
/// 统一管理，换成自绘的行会丢掉菜单的焦点顺序与返回键处理。
///
/// 行首默认没有图标，行尾只在选中时画对勾；[titleStyle] 供筛选菜单的组标题
/// 换成小一号的说明文字。
class GroupMenuRow extends StatelessWidget with forui.FTileMixin {
  const GroupMenuRow({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.selected = false,
    this.enabled = true,
    this.onPress,
    this.titleStyle,
    this.subtitleStyle,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final bool selected;
  final bool enabled;
  final VoidCallback? onPress;
  final TextStyle? titleStyle;
  final TextStyle? subtitleStyle;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.colors.onSurfaceVariant;
    final titleColor = enabled ? null : muted;
    final titleTextStyle = (titleStyle ?? theme.text.bodyLarge).copyWith(
      color: titleColor,
    );
    final subtitleTextStyle =
        subtitleStyle ?? theme.text.bodySmall.copyWith(color: muted);
    return forui.FTile.raw(
      enabled: enabled,
      selected: selected,
      onPress: enabled ? onPress : null,
      // 行内自己留出与 GroupRow 相同的边距，Forui 的 raw 内容边距清零。
      style: forui.FItemStyleDelta.delta(
        rawContentStyle: forui.FRawItemContentStyleDelta.delta(
          padding: forui.EdgeInsetsGeometryDelta.value(EdgeInsets.zero),
        ),
      ),
      child: Padding(
        padding: _rowPadding(theme, hasSubtitle: subtitle != null),
        child: Row(
          children: [
            if (leading case final leading?) ...[
              leading,
              SizedBox(width: theme.space.md),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: titleTextStyle),
                  if (subtitle case final subtitle?) ...[
                    SizedBox(height: theme.space.xs),
                    Text(subtitle, style: subtitleTextStyle),
                  ],
                ],
              ),
            ),
            if (selected) ...[
              SizedBox(width: theme.space.sm),
              Icon(FLucideIcons.check, size: 16, color: theme.colors.primary),
            ],
          ],
        ),
      ),
    );
  }
}

/// 同一张卡片里两组内容之间的分隔线：1 像素高，上下各留一档间距。
///
/// 设置页、引导页与购买面板原先各写一份同样的 `Padding` 加 `ColoredBox`；
/// 默认上下各留 `space.md`，紧凑的分组传 `space.sm`。线色取
/// [ZhixinColors.outlineVariant]，与对话框、面板的描边同一档。
class CardDivider extends StatelessWidget {
  const CardDivider({super.key, this.gap});

  /// 上下各留的间距；为空时取 `space.md`。
  final double? gap;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: gap ?? theme.space.md),
      child: SizedBox(
        height: 1,
        child: ColoredBox(color: theme.colors.outlineVariant),
      ),
    );
  }
}

/// 发丝分隔线：对齐 1 个物理像素高，用于分组列表的行间与浮层里的动作分隔，颜色默认
/// 取容器描边色。避免固定 0.5 逻辑像素在 2.75x/3x 屏上落成非整数物理像素导致滚动
/// 闪烁。卡片内两组内容之间的分段仍用 [CardDivider]。
class HairlineDivider extends StatelessWidget {
  const HairlineDivider({
    super.key,
    this.indent = 0,
    this.endIndent = 0,
    this.color,
  });

  final double indent;
  final double endIndent;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final hairline = dpr > 0 ? 1.0 / dpr : 0.5;
    return Divider(
      height: hairline,
      thickness: hairline,
      indent: indent,
      endIndent: endIndent,
      color: color ?? context.zhixin.colors.outlineVariant,
    );
  }
}

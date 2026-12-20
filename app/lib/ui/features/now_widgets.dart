import 'dart:async';
import 'dart:math' as math;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/context_service.dart';
import '../../domain/rules/time_format.dart' show clockDuration;
import '../design/theme.dart';
import '../design/zhixin_composer.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_glass.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../shared/workspace_widgets.dart';

/// 今天页的左右页边；比其它页面收一档，方案第 5 节写 20。
const double nowPageInset = 20;

/// 区块之间用留白与细线分开，间距取 28。
const double nowBlockGap = 28;

/// 达到这个宽度时今天页分两栏：左温故与时间条，右接着来与事项。
const double nowWideBreakpoint = 740;

/// 今天页与“我的”这类分栏总览页在大屏上的最大内容宽度：平板横屏两栏各有
/// 五百来点，不在 720 的单栏阅读宽度里挤两栏。
const double dashboardMaxWidth = 1040;

/// 手机横屏（矮窗口）时内容区达到这个宽度就分两栏，每栏约 270 宽，
/// 温故的十格与大数字仍放得下。
const double nowLandscapeSplitWidth = 560;

/// 今天页顶栏：左边头像与当前人格名，右边查找；不再放新建圆钮。
///
/// 常规字号下总高与其它页眉同为 56，内容净高 44，放大字号时随文字顺延；人格名
/// 取根页标题字号，查找胶囊与顶栏动作同高。头像与名字是同一个点按区域，
/// 打开人格面板。
class NowHeader extends StatelessWidget {
  const NowHeader({
    super.key,
    required this.personaLabel,
    required this.onPersona,
    required this.onSearch,
    this.personaIcon,
  });

  final String personaLabel;
  final IconData? personaIcon;
  final VoidCallback onPersona;
  final VoidCallback onSearch;

  static const double actionSize = kHeaderActionHeight;
  static const double avatarSize = 32;
  static const double verticalPadding = 6;
  static const double _personaGap = 16;

  /// 22 号字的八个汉字加头像、间隔与箭头正好放得下。
  static const double _personaMaxWidth = 240;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final scrollProgress = ZhixinHeaderScrollScope.maybeOf(context);
    final bar = SafeArea(
      bottom: false,
      child: PageWidth(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            nowPageInset,
            verticalPadding,
            nowPageInset,
            verticalPadding,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: actionSize),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 窄屏先给查找入口留出图标和“查找”两字的位置，人格名超出就省略；
                // 普通手机宽度下八个汉字与完整的查找说明都能放下。
                final personaMaxWidth = math.max(
                  0.0,
                  math.min(
                    _personaMaxWidth,
                    constraints.maxWidth - _personaGap - NowSearchPill.minWidth,
                  ),
                );
                return Row(
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: personaMaxWidth),
                      child: NowPersonaButton(
                        label: personaLabel,
                        icon: personaIcon,
                        onPressed: onPersona,
                      ),
                    ),
                    const SizedBox(width: _personaGap),
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: NowSearchPill(
                          key: const ValueKey('now-search'),
                          onPressed: onSearch,
                        ),
                      ),
                    ),
                  ],
                );
              },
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

/// 今天页顶栏右侧的查找入口：一枚写着“查找”的玻璃胶囊，而不是一颗孤零零的
/// 放大镜。
///
/// 首页是最常从这里开始找东西的地方，入口长得像搜索框，一眼看得出能搜什么；
/// 胶囊按顶栏剩余宽度伸缩，最宽 [maxWidth]，窄到放不下说明时只留“查找”两字。
/// 底座与标题栏右侧的玻璃按钮同一种材质、同一档净高、同一档图标，按下时鼓起、
/// 从指尖亮起。
class NowSearchPill extends StatelessWidget {
  const NowSearchPill({super.key, required this.onPressed});

  final VoidCallback onPressed;

  static const double height = kHeaderActionHeight;
  static const double maxWidth = 300;

  /// 窄屏上留给查找入口的最小宽度：左右各 14、20 的图标与 8 的间隔之外，
  /// 还放得下 1.3 倍字号的两个字“查找”。
  static const double minWidth = 96;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final style = theme.text.control.copyWith(color: colors.onSurfaceVariant);
    return Semantics(
      button: true,
      label: '查找题目、材料与讨论',
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: PressFeedback.glass(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onPressed,
            child: ZhixinLiquidGlass(
              subtleShadow: true,
              interactive: true,
              borderRadius: BorderRadius.circular(height / 2),
              child: SizedBox(
                height: height,
                width: double.infinity,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // 图标 20 加间隔 8 之外还放得下整句说明时写全，
                      // 否则只写“查找”。
                      final roomy = constraints.maxWidth >= 184;
                      return Row(
                        children: [
                          Icon(
                            FLucideIcons.search,
                            size: 20,
                            color: colors.onSurface,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              roomy ? '查找题目、材料与讨论' : '查找',
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.fade,
                              style: style,
                            ),
                          ),
                        ],
                      );
                    },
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

/// 顶栏左侧的人格入口：32dp 圆头像、当前人格名与一个向下的小箭头。
///
/// 人格名与根页标题同档 22 号字，头像、箭头与文字在 44 高的点按区域内居中。
/// 没有启用人格或清单读不出来时名字写“知新”、头像用与内置人格同规格的 Lucide
/// 新芽线稿图标；自定义人格取名字第一个字。点按打开人格面板。
class NowPersonaButton extends StatelessWidget {
  const NowPersonaButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final glyphKey = ValueKey((
      icon,
      label.isEmpty ? '知' : label.substring(0, 1),
    ));
    final glyph = icon != null
        ? Icon(icon, key: glyphKey, size: 18, color: colors.onPrimaryContainer)
        : Text(
            label.isEmpty ? '知' : label.substring(0, 1),
            key: glyphKey,
            style: theme.text.labelLarge.copyWith(
              color: colors.onPrimaryContainer,
            ),
          );
    final avatar = Container(
      key: const ValueKey('now-persona-avatar'),
      width: NowHeader.avatarSize,
      height: NowHeader.avatarSize,
      decoration: ShapeDecoration(
        color: colors.primaryContainer,
        shape: const CircleBorder(),
      ),
      child: Center(child: glyph),
    );
    return Semantics(
      button: true,
      label: '切换对话风格：$label',
      excludeSemantics: true,
      child: forui.FTappable.static(
        onPress: onPressed,
        behavior: HitTestBehavior.opaque,
        child: PressFeedback.scale(
          scale: 0.97,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                avatar,
                const SizedBox(width: 9),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.text.titleLarge.copyWith(
                      fontSize: kRootHeaderTitleSize,
                      color: colors.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  FLucideIcons.chevronDown,
                  size: 16,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 区块的小标题：左边标题，右边写一句数量说明或一个文字入口。
class NowSectionHeader extends StatelessWidget {
  const NowSectionHeader({
    super.key,
    required this.title,
    this.meta,
    this.action,
  });

  final String title;
  final String? meta;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Text(
            title,
            style: theme.text.titleSmall.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: theme.colors.onSurface,
            ),
          ),
        ),
        if (action != null)
          action!
        else if (meta != null)
          Text(
            meta!,
            style: theme.text.labelMedium.copyWith(
              fontSize: 13,
              color: theme.colors.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// 区块标题右侧的文字入口，例如“全部事项”；可点区域高 44。
class NowTextLink extends StatelessWidget {
  const NowTextLink({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      excludeSemantics: true,
      child: forui.FTappable.static(
        onPress: onPressed,
        behavior: HitTestBehavior.opaque,
        child: PressFeedback.dim(
          enabled: onPressed != null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
            child: Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                widthFactor: 1,
                heightFactor: 1,
                child: Text(
                  label,
                  style: theme.text.labelLarge.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: onPressed == null
                        ? theme.colors.onSurfaceVariant
                        : theme.colors.primary,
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

/// 今天页的主操作按钮：整行铺满的胶囊按钮，高 48。
class NowPrimaryButton extends StatelessWidget {
  const NowPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final foreground = onPressed == null
        ? colors.onSurfaceVariant
        : colors.onPrimary;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      excludeSemantics: true,
      child: PressFeedback.scale(
        scale: 0.98,
        enabled: onPressed != null,
        child: Material(
          color: onPressed == null ? colors.skeleton : colors.primary,
          shape: RoundedSuperellipseBorder(borderRadius: theme.radius.pill),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (icon != null) ...[
                        Icon(icon, size: 18, color: foreground),
                        const SizedBox(width: 6),
                      ],
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.text.control.copyWith(
                          fontWeight: FontWeight.w600,
                          color: foreground,
                        ),
                      ),
                    ],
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

/// 操作行右侧的专注入口：空闲写“专注”，计时中显示读数胶囊，待确认时写提醒。
///
/// 点按始终打开同一个专注计时面板；读数与待确认状态直接读页面传入的计时值。
class NowFocusButton extends StatelessWidget {
  const NowFocusButton({
    super.key,
    required this.active,
    required this.pending,
    required this.elapsed,
    required this.onPressed,
  });

  final bool active;
  final bool pending;
  final Duration elapsed;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final background = pending ? colors.attentionContainer : colors.primarySoft;
    final foreground = pending ? colors.onAttentionContainer : colors.primary;
    final label = pending
        ? '专注待确认'
        : active
        ? '专注 ${clockDuration(elapsed)}'
        : '专注';
    final icon = pending ? FLucideIcons.triangleAlert : FLucideIcons.timer;
    return Semantics(
      button: true,
      label: pending
          ? '专注待确认，点开计时面板'
          : active
          ? '专注计时中，点开计时面板'
          : '开始专注计时',
      excludeSemantics: true,
      child: PressFeedback.scale(
        scale: 0.97,
        child: Material(
          color: background,
          shape: RoundedSuperellipseBorder(borderRadius: theme.radius.pill),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 15),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 18, color: foreground),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      maxLines: 1,
                      style: theme.text.labelLarge.copyWith(
                        color: foreground,
                        fontFeatures: theme.text.figures.fontFeatures,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// “接着来”的一行：左边一道竖条，中间标题与次行，右侧写状态而不是图标。
class NowContinueRow extends StatelessWidget {
  const NowContinueRow({
    super.key,
    required this.barColor,
    required this.title,
    required this.meta,
    required this.trailing,
    required this.onPressed,
    this.trailingColor,
    this.titleStrong = false,
  });

  final Color barColor;
  final String title;
  final List<String> meta;
  final String trailing;
  final Color? trailingColor;
  final bool titleStrong;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final metaStyle = theme.text.bodySmall.copyWith(
      fontSize: 13,
      color: colors.onSurfaceVariant,
    );
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onPressed,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(width: 1),
                Container(
                  width: 3,
                  decoration: BoxDecoration(
                    color: barColor,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.text.bodyLarge.copyWith(
                            fontSize: 15,
                            height: 1.4,
                            fontWeight: titleStrong
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: colors.onSurface,
                          ),
                        ),
                        if (meta.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Wrap(
                            spacing: 10,
                            runSpacing: 2,
                            children: [
                              for (final item in meta)
                                Text(item, style: metaStyle),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
                      trailing,
                      maxLines: 2,
                      textAlign: TextAlign.right,
                      style: theme.text.bodySmall.copyWith(
                        fontSize: 13,
                        color: trailingColor ?? colors.onSurfaceVariant,
                        fontFeatures: theme.text.figures.fontFeatures,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 2),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 快到期的事项一行：行首圆圈完成，正文进入事项详情，右侧写截止说法。
class NowPlanRow extends StatelessWidget {
  const NowPlanRow({
    super.key,
    required this.completeKey,
    required this.title,
    required this.meta,
    required this.dueLabel,
    required this.overdue,
    required this.onComplete,
    required this.onPressed,
  });

  final Key completeKey;
  final String title;
  final List<String> meta;
  final String dueLabel;
  final bool overdue;
  final VoidCallback onComplete;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final metaStyle = theme.text.bodySmall.copyWith(
      fontSize: 13,
      color: colors.onSurfaceVariant,
    );
    final circle = Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: colors.outline, width: 1.8),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Semantics(
            button: true,
            label: '完成「$title」',
            child: forui.FTappable.static(
              key: completeKey,
              onPress: onComplete,
              behavior: HitTestBehavior.opaque,
              child: Padding(padding: const EdgeInsets.all(13), child: circle),
            ),
          ),
          Expanded(
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: onPressed,
                splashFactory: NoSplash.splashFactory,
                highlightColor: Colors.transparent,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.text.bodyLarge.copyWith(
                          fontSize: 15,
                          height: 1.4,
                          fontWeight: overdue
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: colors.onSurface,
                        ),
                      ),
                      if (meta.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Wrap(
                          spacing: 10,
                          runSpacing: 2,
                          children: [
                            for (final item in meta)
                              Text(item, style: metaStyle),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Padding(
            padding: const EdgeInsets.only(right: 2),
            child: Text(
              dueLabel,
              maxLines: 1,
              style: theme.text.bodySmall.copyWith(
                fontSize: 13,
                fontWeight: overdue ? FontWeight.w600 : FontWeight.w400,
                color: overdue ? colors.onSurface : colors.onSurfaceVariant,
                fontFeatures: theme.text.figures.fontFeatures,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 空库首屏的一行起步动作：浅灰底、左边类型图标、右边标题与一句说明。
class NowStarterTile extends StatelessWidget {
  const NowStarterTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onPressed,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Material(
      color: colors.surfaceContainerHigh,
      shape: RoundedSuperellipseBorder(borderRadius: theme.radius.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: ShapeDecoration(
                  color: colors.surface,
                  shape: const CircleBorder(),
                ),
                child: Center(
                  child: Icon(icon, size: 20, color: colors.primary),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.text.bodyLarge.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: theme.text.bodySmall.copyWith(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 首读骨架：只有温故区的几根灰条，不套卡片，避免读之前先闪一整屏空框。
class NowSkeleton extends StatelessWidget {
  const NowSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final color = theme.colors.skeleton;
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(5),
      ),
    );
    return Semantics(
      label: '正在读取今天的学习安排',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            bar(52, 12),
            const SizedBox(height: 18),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                bar(92, 52),
                const SizedBox(width: 10),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: bar(64, 12),
                ),
                const SizedBox(width: 18),
                // 骨架也按可用宽度收缩：363 宽的手机上固定 180 的右条会挤出页边。
                Expanded(child: bar(double.infinity, 8)),
              ],
            ),
            const SizedBox(height: 22),
            Row(
              children: [
                Expanded(child: bar(double.infinity, 48)),
                const SizedBox(width: 10),
                bar(92, 48),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 常驻输入条：沿用 [ComposerFrame]，左边加号打开附件抽屉，右边是相机或发送。
///
/// 输入框为空时右侧显示相机，点按直接拍题；写了字之后换成发送箭头，也可以按
/// 键盘上的发送键提交。占位文字“知新：问点什么，或拍一道题”与温故区呼应。
class NowComposerBar extends StatelessWidget {
  const NowComposerBar({
    this.compact = false,
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onSend,
    required this.onAdd,
    required this.onCamera,
    this.busy = false,
  });

  final bool compact;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSend;
  final VoidCallback onAdd;
  final VoidCallback onCamera;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return ComposerFrame(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          _ComposerIconButton(
            key: const ValueKey('now-composer-add'),
            tooltip: '添加内容',
            icon: FLucideIcons.plus,
            onPressed: busy ? null : onAdd,
            filled: false,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: forui.FTextField(
              key: const ValueKey('now-composer-input'),
              control: .managed(controller: controller),
              focusNode: focusNode,
              enabled: !busy,
              minLines: 1,
              maxLines: compact ? 1 : 5,
              textAlignVertical: TextAlignVertical.center,
              textInputAction: TextInputAction.send,
              onSubmit: busy ? null : (_) => onSend(),
              hint: '知新：问点什么，或拍一道题',
              style: .delta(
                constraints: const BoxConstraints(minHeight: 44),
                border: .delta([.all(InputBorder.none)]),
                color: .delta([.all(Colors.transparent)]),
                contentPadding: const .value(
                  EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) {
              final hasText = value.text.trim().isNotEmpty;
              return Padding(
                padding: const EdgeInsets.only(right: 2),
                child: hasText
                    ? _ComposerIconButton(
                        key: const ValueKey('now-composer-send'),
                        tooltip: '发送',
                        icon: FLucideIcons.arrowUp,
                        onPressed: busy ? null : onSend,
                        filled: true,
                      )
                    : _ComposerIconButton(
                        key: const ValueKey('now-composer-camera'),
                        tooltip: '拍题',
                        icon: FLucideIcons.camera,
                        onPressed: busy ? null : onCamera,
                        filled: true,
                      ),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// 输入条里的一枚圆形图标按钮：固定 44 见方，窄屏上不会被按钮自身的内边距挤宽。
class _ComposerIconButton extends StatelessWidget {
  const _ComposerIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    required this.filled,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      excludeSemantics: true,
      child: PressFeedback.scale(
        scale: 0.96,
        enabled: onPressed != null,
        child: Material(
          color: filled ? colors.primary : Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: Icon(
                  icon,
                  size: filled ? 19 : 22,
                  color: filled ? colors.onPrimary : colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 主动抽查的选择结果：目标可空（全部），标签为空表示不限。
typedef NowReviewSelection = ({String? goalId, List<String> tagIds});

/// 打开主动抽查的目标与知识点筛选面板；取消返回空。
Future<NowReviewSelection?> showNowActiveReviewSheet(BuildContext context) {
  return showZhixinSheet<NowReviewSelection>(
    context: context,
    title: '主动抽查',
    subtitle: '按目标和知识点挑题，已掌握的题也会出现。',
    detents: const [0.72, 0.94],
    builder: (sheetContext) => const _NowActiveReviewSheet(),
  );
}

class _NowActiveReviewSheet extends StatefulWidget {
  const _NowActiveReviewSheet();

  @override
  State<_NowActiveReviewSheet> createState() => _NowActiveReviewSheetState();
}

class _NowActiveReviewSheetState extends State<_NowActiveReviewSheet> {
  String? _goalId;
  final Set<String> _tagIds = {};
  ActiveReviewOptions? _options;
  bool _loading = true;
  bool _failed = false;
  int _loadToken = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_options == null && !_failed) unawaited(_load());
  }

  Future<void> _load() async {
    _loadToken++;
    final token = _loadToken;
    final goalId = _goalId;
    try {
      final options = await AppScope.of(context).chat.context
          .activeReviewOptions(goalId: goalId);
      if (!mounted || token != _loadToken) return;
      setState(() {
        _options = options;
        _tagIds.removeWhere((id) => !options.tags.any((tag) => tag.id == id));
        _loading = false;
        _failed = false;
      });
    } catch (_) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _loading = false;
        _failed = true;
        _options = null;
      });
    }
  }

  void _retryLoad() {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    unawaited(_load());
  }

  void _selectGoal(String? goalId) {
    if (_goalId == goalId && !_failed) return;
    setState(() {
      _goalId = goalId;
      _tagIds.clear();
      _options = null;
      _loading = true;
      _failed = false;
    });
    unawaited(_load());
  }

  void _toggleTag(String tagId) {
    setState(() {
      if (!_tagIds.add(tagId)) _tagIds.remove(tagId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final options = _options;
    if (options == null) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: theme.space.xl),
        child: _failed
            ? InlineNotice(
                message: '筛选条件没有读出来，可以重试再读一次。',
                onRetry: _retryLoad,
                margin: EdgeInsets.zero,
              )
            : Center(
                child: Text(
                  '正在读取目标与知识点…',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ),
      );
    }
    final goals = options.goals;
    final tags = options.tags;
    return ZhixinSheetList(
      children: [
        const ZhixinSheetSection(first: true, title: '目标'),
        GroupCard(
          children: [
            ZhixinSheetOption(
              key: const ValueKey('active-review-goal-all'),
              title: '全部目标',
              selected: _goalId == null,
              onPress: () => _selectGoal(null),
            ),
            for (final goal in goals)
              ZhixinSheetOption(
                key: ValueKey('active-review-goal-${goal.id}'),
                title: goal.title,
                selected: _goalId == goal.id,
                onPress: () => _selectGoal(goal.id),
              ),
          ],
        ),
        const ZhixinSheetSection(title: '知识点', description: '可多选；不选表示不限。'),
        if (_loading)
          Padding(
            padding: EdgeInsets.symmetric(vertical: theme.space.md),
            child: Text(
              '正在读取知识点…',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          )
        else if (tags.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: theme.space.sm),
            child: Text(
              '还没有可用的知识点标签，可以不选直接开始。',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          )
        else
          GroupCard(
            children: [
              for (final tag in tags)
                ZhixinSheetOption(
                  key: ValueKey('active-review-tag-${tag.id}'),
                  title: tag.name,
                  selected: _tagIds.contains(tag.id),
                  onPress: () => _toggleTag(tag.id),
                ),
            ],
          ),
        SizedBox(height: theme.space.lg),
        NowPrimaryButton(
          key: const ValueKey('active-review-confirm'),
          label: '开始抽查',
          onPressed: _loading
              ? null
              : () => Navigator.of(context).pop<NowReviewSelection>((
                  goalId: _goalId,
                  tagIds: _tagIds.toList(growable: false),
                )),
        ),
      ],
    );
  }
}

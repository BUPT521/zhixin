import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';
import 'workspace_widgets.dart';

/// 长按预览菜单中的单个动作项。
class ZhixinContextAction {
  const ZhixinContextAction({
    required this.label,
    required this.onSelected,
    this.icon,
    this.destructive = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback onSelected;
  final bool destructive;
}

/// 列表行左右滑动触发的快捷动作。
class ZhixinSwipeAction {
  const ZhixinSwipeAction({
    required this.label,
    required this.icon,
    required this.onTriggered,
    this.backgroundColor,
    this.destructive = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTriggered;
  final Color? backgroundColor;
  final bool destructive;
}

/// 为列表项统一提供 iOS 风格的长按预览菜单（Context Menu）与行内左右滑快捷动作
/// （Swipe Actions）。
///
/// - 长按卡片触发中等触觉反馈，弹出背景模糊的预览态卡片与紧凑动作列表；
/// - 左右滑行内动作采用 `confirmDismiss` 拦截并弹回，动作执行后由数据流驱动
///   列表刷新，不直接把节点从树中硬移除。
class ZhixinInteractiveRow extends StatelessWidget {
  const ZhixinInteractiveRow({
    required this.rowKey,
    required this.child,
    this.previewTitle,
    this.previewSubtitle,
    this.contextActions = const [],
    this.leadingSwipe,
    this.trailingSwipe,
    this.clipRadius,
    super.key,
  });

  final Key rowKey;
  final Widget child;
  final String? previewTitle;
  final String? previewSubtitle;
  final List<ZhixinContextAction> contextActions;

  /// 向右滑动（从左到右）触发的快捷动作。
  final ZhixinSwipeAction? leadingSwipe;

  /// 向左滑动（从右到左）触发的快捷动作。
  final ZhixinSwipeAction? trailingSwipe;

  /// 滑动底色裁切用的圆角；为空时按独立卡片的圆角。行收进分组卡片之后由外层
  /// 卡片负责圆角，这里传 `BorderRadius.zero`，中间行的裁切不再带圆角。
  final BorderRadius? clipRadius;

  @override
  Widget build(BuildContext context) {
    Widget current = child;

    if (contextActions.isNotEmpty) {
      current = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: () => _showContextMenu(context),
        child: current,
      );
    }

    final leading = leadingSwipe;
    final trailing = trailingSwipe;
    if (leading == null && trailing == null) return current;

    final direction = switch ((leading != null, trailing != null)) {
      (true, true) => DismissDirection.horizontal,
      (true, false) => DismissDirection.startToEnd,
      (false, true) => DismissDirection.endToStart,
      (false, false) => DismissDirection.none,
    };

    return ClipRSuperellipse(
      borderRadius: clipRadius ?? context.zhixin.radius.card,
      child: Dismissible(
        key: rowKey,
        direction: direction,
        movementDuration: context.motionOf(const ZhixinMotion().standard),
        dismissThresholds: const {
          DismissDirection.startToEnd: 0.22,
          DismissDirection.endToStart: 0.22,
        },
        onUpdate: (details) {
          if (details.reached && !details.previousReached) {
            ZhixinHaptics.selection();
          }
        },
        background: leading == null
            ? const SizedBox.shrink()
            : _SwipeBackground(
                action: leading,
                alignment: Alignment.centerLeft,
              ),
        secondaryBackground: trailing == null
            ? const SizedBox.shrink()
            : _SwipeBackground(
                action: trailing,
                alignment: Alignment.centerRight,
              ),
        confirmDismiss: (dir) async {
          final action = dir == DismissDirection.startToEnd
              ? leading
              : trailing;
          if (action != null) {
            if (action.destructive) {
              ZhixinHaptics.warning();
            } else {
              ZhixinHaptics.light();
            }
            action.onTriggered();
          }
          return false;
        },
        child: current,
      ),
    );
  }

  Future<void> _showContextMenu(BuildContext context) async {
    ZhixinHaptics.medium();
    final reduceMotion = context.reduceMotion;
    final reduceTransparency = context.reduceTransparency;
    const motion = ZhixinMotion();
    final selected = await showGeneralDialog<ZhixinContextAction>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭快捷菜单',
      barrierColor: Colors.black.withValues(
        alpha: reduceTransparency ? 0.45 : 0.28,
      ),
      transitionDuration: context.motionOf(motion.standard),
      pageBuilder: (dialogContext, _, _) => _ContextMenuCard(
        title: previewTitle,
        subtitle: previewSubtitle,
        actions: contextActions,
        reduceTransparency: reduceTransparency,
      ),
      transitionBuilder: (dialogContext, animation, _, child) {
        final backdrop = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.of(dialogContext).pop(),
          child: reduceTransparency
              ? const SizedBox.expand()
              : BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                  child: const SizedBox.expand(),
                ),
        );
        final card = Center(
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: dialogContext.zhixin.space.xl,
            ),
            child: child,
          ),
        );
        if (reduceMotion) {
          return Stack(fit: StackFit.expand, children: [backdrop, card]);
        }
        final reversing = animation.status == AnimationStatus.reverse;
        final fadeAnimation = animation.drive(
          CurveTween(curve: reversing ? motion.exit : motion.enter),
        );
        final scaleAnimation = animation.drive(
          CurveTween(curve: reversing ? motion.exit : motion.springSnappy),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            // 模糊层固定占满全屏只做透明度渐变，避免跟着菜单卡片一起缩放露边。
            FadeTransition(opacity: fadeAnimation, child: backdrop),
            FadeTransition(
              opacity: fadeAnimation,
              child: ScaleTransition(
                scale: Tween<double>(
                  begin: 0.94,
                  end: 1.0,
                ).animate(scaleAnimation),
                child: card,
              ),
            ),
          ],
        );
      },
    );
    if (selected != null) {
      if (selected.destructive) {
        ZhixinHaptics.warning();
      } else {
        ZhixinHaptics.selection();
      }
      selected.onSelected();
    }
  }
}

class _SwipeBackground extends StatelessWidget {
  const _SwipeBackground({required this.action, required this.alignment});

  final ZhixinSwipeAction action;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final bg =
        action.backgroundColor ??
        (action.destructive ? theme.colors.error : theme.colors.primary);
    final fg = action.destructive
        ? theme.colors.onError
        : theme.colors.onPrimary;
    final isLeft = alignment == Alignment.centerLeft;
    return Container(
      alignment: alignment,
      padding: EdgeInsets.symmetric(horizontal: theme.space.lg),
      color: bg,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isLeft) ...[
            Text(
              action.label,
              style: theme.text.labelLarge.copyWith(color: fg),
            ),
            SizedBox(width: theme.space.xs),
          ],
          Icon(action.icon, color: fg, size: 18),
          if (isLeft) ...[
            SizedBox(width: theme.space.xs),
            Text(
              action.label,
              style: theme.text.labelLarge.copyWith(color: fg),
            ),
          ],
        ],
      ),
    );
  }
}

class _ContextMenuCard extends StatelessWidget {
  const _ContextMenuCard({
    required this.title,
    required this.subtitle,
    required this.actions,
    required this.reduceTransparency,
  });

  final String? title;
  final String? subtitle;
  final List<ZhixinContextAction> actions;
  final bool reduceTransparency;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = Theme.of(context).brightness == Brightness.light;
    final surface = reduceTransparency
        ? theme.colors.card
        : theme.colors.card.withValues(alpha: light ? 0.94 : 0.90);

    final borderShape = RoundedSuperellipseBorder(
      borderRadius: theme.radius.card,
      side: BorderSide(
        color: theme.colors.outlineVariant.withValues(alpha: 0.7),
        width: 0.5,
      ),
    );
    final clipShape = RoundedSuperellipseBorder(
      borderRadius: theme.radius.card,
    );
    const splashFactory = NoSplash.splashFactory;

    final menuCard = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null && title!.trim().isNotEmpty) ...[
            Material(
              color: surface,
              shape: borderShape,
              clipBehavior: Clip.antiAlias,
              elevation: 0,
              child: Padding(
                padding: EdgeInsets.all(theme.space.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.titleSmall,
                    ),
                    if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                      SizedBox(height: theme.space.tight),
                      Text(
                        subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.text.bodySmall.copyWith(
                          color: theme.colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            SizedBox(height: theme.space.sm),
          ],
          Material(
            color: surface,
            shape: borderShape,
            clipBehavior: Clip.antiAlias,
            elevation: 0,
            child: ClipPath(
              clipper: ShapeBorderClipper(shape: clipShape),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < actions.length; i++) ...[
                    if (i > 0)
                      HairlineDivider(
                        color: theme.colors.outlineVariant.withValues(
                          alpha: 0.7,
                        ),
                      ),
                    InkWell(
                      splashFactory: splashFactory,
                      onTap: () => Navigator.of(context).pop(actions[i]),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: theme.space.md,
                          vertical: 13,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                actions[i].label,
                                style: theme.text.bodyMedium.copyWith(
                                  color: actions[i].destructive
                                      ? theme.colors.error
                                      : theme.colors.onSurface,
                                  fontWeight: actions[i].destructive
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                              ),
                            ),
                            if (actions[i].icon case final icon?)
                              Icon(
                                icon,
                                size: 18,
                                color: actions[i].destructive
                                    ? theme.colors.error
                                    : theme.colors.onSurfaceVariant,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );

    return GestureDetector(onTap: () {}, child: menuCard);
  }
}

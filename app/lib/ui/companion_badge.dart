import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// 首页头像和新讨论图标共用的光环。只缩放装饰，中心图标和点击范围保持不变。
class CompanionBadge extends StatelessWidget {
  const CompanionBadge({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.highContrastOf(context)) return child;
    final theme = context.zhixin;
    final accent = theme.colors.primary;
    final ring = DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: accent.withValues(alpha: 0.07),
        border: Border.all(color: accent.withValues(alpha: 0.14)),
      ),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          left: -7,
          top: -7,
          right: -7,
          bottom: -7,
          child: context.reduceMotion
              ? ring
              : TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.8, end: 1),
                  duration: theme.motion.page,
                  curve: theme.motion.springGentle,
                  builder: (_, scale, child) =>
                      Transform.scale(scale: scale, child: child),
                  child: ring,
                ),
        ),
        child,
      ],
    );
  }
}

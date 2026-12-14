import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// 首页头像和新讨论图标共用的光环。只缩放装饰，中心图标和点击范围保持不变。
class CompanionBadge extends StatelessWidget {
  const CompanionBadge({super.key, required this.child});

  final Widget child;

  Widget _ring(
    BuildContext context, {
    required double progress,
    required double scale,
  }) {
    final theme = context.zhixin;
    final light = context.isLight;
    final accent = theme.colors.primary;
    final t = progress.clamp(0.0, 1.0);
    final ring = DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [
            accent.withValues(alpha: (light ? 0.11 : 0.18) * t),
            accent.withValues(alpha: (light ? 0.04 : 0.07) * t),
          ],
        ),
        border: Border.all(
          color: accent.withValues(alpha: (light ? 0.15 : 0.24) * t),
        ),
      ),
    );
    if (scale == 1.0) return ring;
    return Transform.scale(scale: scale, child: ring);
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.highContrastOf(context)) return child;
    final theme = context.zhixin;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          left: -7,
          top: -7,
          right: -7,
          bottom: -7,
          child: context.reduceMotion
              ? _ring(context, progress: 1, scale: 1)
              : TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: theme.motion.page,
                  curve: theme.motion.springGentle,
                  builder: (context, progress, _) => _ring(
                    context,
                    progress: progress,
                    scale: lerpDouble(0.84, 1.0, progress)!,
                  ),
                ),
        ),
        child,
      ],
    );
  }
}

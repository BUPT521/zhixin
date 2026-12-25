import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// 新讨论空状态图标的光环。只缩放装饰，中心图标和点击范围保持不变。
class CompanionBadge extends StatelessWidget {
  const CompanionBadge({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.highContrastOf(context)) return child;
    final theme = context.zhixin;
    final light = context.isLight;
    final accent = theme.colors.primary;
    // 光环着色器只在 build 时生成一次，动画期间隔离在重绘边界内，仅改合成透明度与缩放。
    final ring = RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              accent.withValues(alpha: light ? 0.11 : 0.18),
              accent.withValues(alpha: light ? 0.04 : 0.07),
            ],
          ),
          border: Border.all(
            color: accent.withValues(alpha: light ? 0.15 : 0.24),
          ),
        ),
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
                  tween: Tween(begin: 0, end: 1),
                  duration: theme.motion.page,
                  curve: theme.motion.springGentle,
                  child: ring,
                  builder: (context, progress, cachedRing) {
                    final t = progress.clamp(0.0, 1.0);
                    final scale = lerpDouble(0.84, 1.0, progress)!;
                    final faded = t >= 1.0
                        ? cachedRing!
                        : Opacity(opacity: t, child: cachedRing);
                    if (scale == 1.0) return faded;
                    return Transform.scale(scale: scale, child: faded);
                  },
                ),
        ),
        child,
      ],
    );
  }
}

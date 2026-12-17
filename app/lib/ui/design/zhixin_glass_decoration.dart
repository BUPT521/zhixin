part of 'zhixin_glass.dart';

// 供浮层容器使用的液态玻璃装饰与绘制器。

/// 供 [forui.FPopover] 等只接受 [Decoration] 的容器使用的液态玻璃装饰。
class ZhixinGlassDecoration extends Decoration {
  const ZhixinGlassDecoration({
    required this.cardColor,
    required this.solidBorderColor,
    required this.light,
    required this.reduceTransparency,
    required this.borderRadius,
    this.subtleShadow = false,
    this.frosted = false,
    this.solidity = 0.80,
  });

  final Color cardColor;
  final Color solidBorderColor;
  final bool light;
  final bool reduceTransparency;
  final BorderRadius borderRadius;
  final bool subtleShadow;
  final bool frosted;

  /// 卡片色纱的实底不透明度，默认 0.80，与磨砂底面的上缘同一档；低于 0.7 时底色
  /// 会明显透上来，内阴影按控制层的写法补回，免得面板的顶缘变成一条平白边。
  final double solidity;

  @override
  Path getClipPath(Rect rect, TextDirection textDirection) {
    final rse = borderRadius
        .resolve(textDirection)
        .toRSuperellipse(rect)
        .deflate(0.5);
    return Path()..addRSuperellipse(rse);
  }

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _ZhixinGlassBoxPainter(this);

  @override
  Decoration? lerpFrom(Decoration? a, double t) {
    if (a is ZhixinGlassDecoration) {
      return ZhixinGlassDecoration(
        cardColor: Color.lerp(a.cardColor, cardColor, t) ?? cardColor,
        solidBorderColor:
            Color.lerp(a.solidBorderColor, solidBorderColor, t) ??
            solidBorderColor,
        light: t < 0.5 ? a.light : light,
        reduceTransparency: t < 0.5 ? a.reduceTransparency : reduceTransparency,
        borderRadius:
            BorderRadius.lerp(a.borderRadius, borderRadius, t) ?? borderRadius,
        subtleShadow: t < 0.5 ? a.subtleShadow : subtleShadow,
        frosted: t < 0.5 ? a.frosted : frosted,
        solidity: a.solidity + (solidity - a.solidity) * t,
      );
    }
    return super.lerpFrom(a, t);
  }

  @override
  Decoration? lerpTo(Decoration? b, double t) {
    if (b is ZhixinGlassDecoration) return b.lerpFrom(this, t);
    return super.lerpTo(b, t);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ZhixinGlassDecoration &&
          cardColor == other.cardColor &&
          solidBorderColor == other.solidBorderColor &&
          light == other.light &&
          reduceTransparency == other.reduceTransparency &&
          borderRadius == other.borderRadius &&
          subtleShadow == other.subtleShadow &&
          frosted == other.frosted &&
          solidity == other.solidity);

  @override
  int get hashCode => Object.hash(
    cardColor,
    solidBorderColor,
    light,
    reduceTransparency,
    borderRadius,
    subtleShadow,
    frosted,
    solidity,
  );
}

class _ZhixinGlassBoxPainter extends BoxPainter {
  const _ZhixinGlassBoxPainter(this.decoration);

  final ZhixinGlassDecoration decoration;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null || size.isEmpty) return;
    final rect = offset & size;
    final direction = configuration.textDirection ?? TextDirection.ltr;
    final rse = decoration.borderRadius
        .resolve(direction)
        .toRSuperellipse(rect);

    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    ZhixinGlassShadowPainter(
      borderRadius: decoration.borderRadius,
      textDirection: direction,
      light: decoration.light,
      reduceTransparency: decoration.reduceTransparency,
      subtle: decoration.subtleShadow,
    ).paint(canvas, size);
    canvas.restore();

    // 面层：没磨砂的浮层也压一层卡片色。菜单与下拉要比控制层更实，背后滚动的正文
    // 只能当底色透上来：面层换算保住边角的透光与明暗，卡片色保证行与行的对比度；
    // 磨砂的（压在模态遮罩上的长按卡片）直接用同一份磨砂渐变底面。
    if (decoration.reduceTransparency) {
      canvas.save();
      canvas.clipRSuperellipse(rse);
      canvas.drawRect(rect, Paint()..color = decoration.cardColor);
      canvas.restore();
    } else {
      // 纱薄到能看见底色时，顶壁内阴影要补回来：它压的是底色而不是卡片。
      if (decoration.solidity < 0.7) {
        ZhixinGlassBevelPainter(
          borderRadius: decoration.borderRadius,
          textDirection: direction,
          pixelRatio: configuration.devicePixelRatio ?? 1,
        ).paint(canvas, size);
      }
      final solidity = decoration.solidity;
      canvas.save();
      canvas.clipRSuperellipse(rse);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = decoration.frosted
              ? ZhixinGlass.frostedGradient(
                  cardColor: decoration.cardColor,
                  light: decoration.light,
                ).createShader(rect)
              : LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    decoration.cardColor.withValues(
                      alpha: (solidity + 0.04).clamp(0.0, 1.0),
                    ),
                    decoration.cardColor.withValues(
                      alpha: solidity.clamp(0.0, 1.0),
                    ),
                  ],
                ).createShader(rect),
      );
      canvas.restore();
    }

    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    if (!decoration.reduceTransparency) {
      ZhixinGlassChromePainter(
        borderRadius: decoration.borderRadius,
        textDirection: direction,
        light: decoration.light,
        reduceTransparency: false,
        solidBorderColor: decoration.solidBorderColor,
        pixelRatio:
            configuration.devicePixelRatio ??
            WidgetsBinding
                .instance
                .platformDispatcher
                .views
                .first
                .devicePixelRatio,
      ).paint(canvas, size);
    }
    canvas.restore();
  }
}

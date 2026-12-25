part of 'zhixin_glass.dart';

// 切面高光、暗色轮廓与纯净外投影画笔。

/// 顶壁内阴影：从顶缘往里压一层很淡的暗，越往里越淡，底壁只有一半。
///
/// 这一层画在面层换算之前，压的是背景而不是玻璃面：换算时自发光再叠上去，所以它只
/// 削减透射进来的光，玻璃本身的亮度不受影响。强度按参考实现取 0.036，短边越大越
/// 明显（最多 1.875 倍），方向性 0.5 让底壁只留一半；着色器可用时按像素法线算，
/// 否则退回上下两条三段渐变。
class ZhixinGlassBevelPainter extends CustomPainter {
  const ZhixinGlassBevelPainter({
    required this.borderRadius,
    required this.textDirection,
    this.pixelRatio = 1,
  });

  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final double pixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final shortSide = size.shortestSide;
    if (shortSide < ZhixinGlass.bevelMinShortSide) return;
    final resolved = borderRadius.resolve(textDirection);

    final progress = _smoothstep(
      ZhixinGlass.bevelDepth * 3.5,
      ZhixinGlass.bevelDepth * 5.0,
      shortSide * 0.5,
    );
    final energy = 1 + (ZhixinGlass.bevelEnergyMax - 1) * progress;
    final strength = ZhixinGlass.bevelStrength * energy;
    if (strength <= 0) return;

    if (ZhixinGlassSurface.available) {
      final shader = ZhixinGlassSurface.shader(
        size: size,
        radius: resolved.topLeft.x,
        pixelRatio: pixelRatio,
        pass: 0,
        bevel: strength,
      );
      if (shader != null) {
        canvas.drawRect(rect, Paint()..shader = shader);
        return;
      }
    }

    final silhouette = resolved.toRSuperellipse(rect);
    final offset = ZhixinGlass.bevelOffset;
    final band = 2 * offset + ZhixinGlass.bevelDepth;
    if (band <= 0) return;

    final top = Rect.fromLTWH(0, 0, size.width, band);
    final bottom = Rect.fromLTWH(0, size.height - band, size.width, band);
    final peak = ((1.5 * offset) / band).clamp(0.0, 0.9);

    canvas.save();
    canvas.clipRSuperellipse(silhouette);
    canvas.drawRect(
      top,
      Paint()
        ..shader = _bandGradient(
          strength: strength,
          peak: peak,
          reversed: false,
        ).createShader(top),
    );
    canvas.drawRect(
      bottom,
      Paint()
        ..shader = _bandGradient(
          // 底壁朝着背面，方向性 0.5 只留一半。
          strength: strength * (1 - ZhixinGlass.bevelDirectionality),
          peak: peak,
          reversed: true,
        ).createShader(bottom),
    );
    canvas.restore();
  }

  LinearGradient _bandGradient({
    required double strength,
    required double peak,
    required bool reversed,
  }) {
    final zero = const Color(0xFF000000).withValues(alpha: 0);
    final tint = const Color(0xFF000000)
        .withValues(alpha: strength.clamp(0.0, 1.0));
    return LinearGradient(
      begin: reversed ? Alignment.bottomCenter : Alignment.topCenter,
      end: reversed ? Alignment.topCenter : Alignment.bottomCenter,
      colors: [zero, tint, zero],
      stops: [0.0, peak, 1.0],
    );
  }

  static double _smoothstep(double edge0, double edge1, double value) {
    final t = ((value - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  @override
  bool shouldRepaint(covariant ZhixinGlassBevelPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.pixelRatio != pixelRatio;
}

/// 悬浮玻璃的切面：顶壁与底壁的加色高光、外缘的暗色轮廓，以及可选的实色描边。
///
/// 高光按加色光画：参考实现把 1.6 的亮度按 0.151 的权重加到面上，落成 SDR 就是一层
/// 白，白面上自然看不出来，透出深色内容的边上才亮起来。柔光不是单独一层，而是高光
/// 同一条线的 0.21 倍、铺到四倍宽。轮廓强度 0.43，顶壁与底壁让给高光（0.43 乘
/// 0.23），两侧最重。着色器可用时按像素法线逐点算，否则退回按上下壁的线性渐变。
class ZhixinGlassChromePainter extends CustomPainter {
  const ZhixinGlassChromePainter({
    required this.borderRadius,
    required this.textDirection,
    required this.light,
    required this.reduceTransparency,
    required this.solidBorderColor,
    this.borderColorOverride,
    this.strokeWidth = 1.0,
    this.strength = 1.0,
    this.pixelRatio = 1,
  });

  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final bool light;
  final bool reduceTransparency;
  final Color solidBorderColor;
  final Color? borderColorOverride;
  final double strokeWidth;

  /// 切面的整体强度；拖动浮起时略微增强。
  final double strength;

  /// 一个逻辑点对应的物理像素数，用来把线宽换算到像素。
  final double pixelRatio;

  static const int _maxCacheEntries = 64;
  static final LinkedHashMap<
    (Size, BorderRadius, TextDirection, double),
    _CachedContour
  >
  _contourCache = LinkedHashMap();
  static final LinkedHashMap<
    (Size, BorderRadius, TextDirection, double),
    _CachedFallbackGlint
  >
  _glintCache = LinkedHashMap();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final resolved = borderRadius.resolve(textDirection);

    if (reduceTransparency) {
      canvas.drawRSuperellipse(
        resolved.toRSuperellipse(rect),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..color = borderColorOverride ?? solidBorderColor,
      );
      return;
    }

    // 给了描边（如输入条聚焦）时由它接管轮廓，不再并排画两条线。
    final showContour = borderColorOverride == null;

    final painted =
        ZhixinGlassSurface.available && _paintShader(canvas, rect, resolved);

    // 外缘的暗色轮廓：压在轮廓之外，深色下是玻璃与亮背景之间那道暗边。这一圈用
    // Skia 描边：线宽固定，不需要逐像素距离，省一遍铺满玻璃的着色器绘制，圆角处
    // 也不会断开。
    if (showContour) {
      final contour = _cachedContour(size, rect, resolved);
      canvas.drawRSuperellipse(contour.rse, contour.paint);
    }
    if (painted) {
      _paintOverride(canvas, rect, resolved);
      return;
    }

    // 高光：先铺四倍宽的柔光，再压 1.2 宽的主线。两条线都是加色的，白面与浅面上
    // 看不出来，压在深色内容上才亮。
    final fallback = _cachedFallbackGlint(size, rect, resolved);
    canvas.drawRSuperellipse(fallback.bleedRse, fallback.bleedPaint);
    canvas.drawRSuperellipse(fallback.mainRse, fallback.mainPaint);

    _paintOverride(canvas, rect, resolved);
  }

  _CachedContour _cachedContour(Size size, Rect rect, BorderRadius resolved) {
    final key = (size, borderRadius, textDirection, strength);
    var entry = _contourCache.remove(key);
    if (entry == null) {
      entry = _CachedContour(
        rse: resolved.toRSuperellipse(
          rect.inflate(ZhixinGlass.contourWidth / 2),
        ),
        paint: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = ZhixinGlass.contourWidth
          ..shader = _contourGradient().createShader(rect),
      );
      if (_contourCache.length >= _maxCacheEntries) {
        _contourCache.remove(_contourCache.keys.first);
      }
    }
    _contourCache[key] = entry;
    return entry;
  }

  _CachedFallbackGlint _cachedFallbackGlint(
    Size size,
    Rect rect,
    BorderRadius resolved,
  ) {
    final key = (size, borderRadius, textDirection, strength);
    var entry = _glintCache.remove(key);
    if (entry == null) {
      final bleedWidth = ZhixinGlass.glintWidth * ZhixinGlass.glintBleedReach;
      final amount =
          ZhixinGlass.glintAmount * strength * ZhixinGlass.glintBleed;
      entry = _CachedFallbackGlint(
        bleedRse: resolved.toRSuperellipse(rect.deflate(bleedWidth / 2)),
        bleedPaint: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = bleedWidth
          ..blendMode = BlendMode.plus
          ..shader = _glintGradient(amount).createShader(rect),
        mainRse: resolved.toRSuperellipse(rect),
        mainPaint: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = ZhixinGlass.glintWidth
          ..blendMode = BlendMode.plus
          ..shader = _glintGradient(ZhixinGlass.glintAmount * strength)
              .createShader(rect),
      );
      if (_glintCache.length >= _maxCacheEntries) {
        _glintCache.remove(_glintCache.keys.first);
      }
    }
    _glintCache[key] = entry;
    return entry;
  }

  /// 着色器路径：只画加色高光，外缘轮廓交给 Skia 描边。
  ///
  /// 在 `uGlint <= glintReference` 时复用同一份参考强度着色器，并用 [BlendMode.dstIn]
  /// 线性缩放强度，避免深浅外观与浮起动画每档各占一个着色器实例。
  bool _paintShader(Canvas canvas, Rect rect, BorderRadius resolved) {
    final targetGlint = ZhixinGlass.glintShaderWeight(light: light) * strength;
    if (targetGlint <= 0) return true;
    final useReference = targetGlint <= ZhixinGlassSurface.glintReference;
    final glint = ZhixinGlassSurface.shader(
      size: rect.size,
      radius: resolved.topLeft.x,
      pixelRatio: pixelRatio,
      pass: 1,
      glint: useReference ? ZhixinGlassSurface.glintReference : targetGlint,
    );
    if (glint == null) return false;
    final paint = Paint()
      ..shader = glint
      ..blendMode = BlendMode.plus;
    if (useReference && targetGlint < ZhixinGlassSurface.glintReference) {
      paint.colorFilter = ColorFilter.mode(
        Color.from(
          alpha: (targetGlint / ZhixinGlassSurface.glintReference).clamp(
            0.0,
            1.0,
          ),
          red: 1,
          green: 1,
          blue: 1,
        ),
        BlendMode.dstIn,
      );
    }
    canvas.drawRect(rect, paint);
    return true;
  }

  /// 聚焦等临时状态用一条主题色描边标出来；切面照旧，不整层换成实色边。
  void _paintOverride(Canvas canvas, Rect rect, BorderRadius resolved) {
    final override = borderColorOverride;
    if (override == null) return;
    canvas.drawRSuperellipse(
      resolved.toRSuperellipse(rect.deflate(strokeWidth / 2)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..color = override,
    );
  }

  /// 上下两壁的加色高光：顶壁与底壁同亮，越过两侧渐隐。
  ///
  /// 参考实现里高光按法线与光的夹角从两侧淡出；这里用 0.14 与 0.86 两个停点取同样的
  /// 线性淡出，小控件上亮线只留在上下两条边上，两侧不会被带成全亮的一圈。
  LinearGradient _glintGradient(double amount) {
    final light = const Color(0xFFFFFFFF)
        .withValues(alpha: amount.clamp(0.0, 1.0));
    final zero = const Color(0xFFFFFFFF).withValues(alpha: 0);
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [light, zero, zero, light],
      stops: const [0.0, 0.14, 0.86, 1.0],
    );
  }

  /// 压在高光消失处的暗色轮廓：两侧最重，顶壁与底壁让给高光。
  LinearGradient _contourGradient() {
    final side = (ZhixinGlass.contourStrength * strength).clamp(0.0, 1.0);
    final end = (side * (1 - ZhixinGlass.contourDirectionality)).clamp(
      0.0,
      1.0,
    );
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        const Color(0xFF000000).withValues(alpha: end),
        const Color(0xFF000000).withValues(alpha: side),
        const Color(0xFF000000).withValues(alpha: side),
        const Color(0xFF000000).withValues(alpha: end),
      ],
      stops: const [0.0, 0.3, 0.7, 1.0],
    );
  }

  @override
  bool shouldRepaint(covariant ZhixinGlassChromePainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.light != light ||
      oldDelegate.reduceTransparency != reduceTransparency ||
      oldDelegate.solidBorderColor != solidBorderColor ||
      oldDelegate.borderColorOverride != borderColorOverride ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.strength != strength ||
      oldDelegate.pixelRatio != pixelRatio;
}

/// 纯净外投影画笔：挖空容器内部，只在外围绘制柔和多层悬浮阴影。
class ZhixinGlassShadowPainter extends CustomPainter {
  const ZhixinGlassShadowPainter({
    required this.borderRadius,
    required this.textDirection,
    required this.light,
    required this.reduceTransparency,
    this.subtle = false,
  });

  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final bool light;
  final bool reduceTransparency;
  final bool subtle;

  static const int _maxCacheEntries = 64;
  static final LinkedHashMap<
    (Size, BorderRadius, TextDirection, bool, bool, bool),
    _CachedShadowGeometry
  >
  _cache = LinkedHashMap();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final key = (
      size,
      borderRadius,
      textDirection,
      light,
      reduceTransparency,
      subtle,
    );
    var entry = _cache.remove(key);
    if (entry == null) {
      final rect = Offset.zero & size;
      final rse = borderRadius.resolve(textDirection).toRSuperellipse(rect);
      final shadows = ZhixinGlass.outerShadows(
        light: light,
        reduceTransparency: reduceTransparency,
        subtle: subtle,
      );
      var maxExtent = 0.0;
      for (final shadow in shadows) {
        final extent =
            shadow.blurRadius * 2 +
            shadow.spreadRadius.abs() +
            math.max(shadow.offset.dx.abs(), shadow.offset.dy.abs());
        if (extent > maxExtent) maxExtent = extent;
      }
      final clipPath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rect.inflate(maxExtent + 8))
        ..addRSuperellipse(rse);
      final layers = [
        for (final shadow in shadows)
          (rse: rse.shift(shadow.offset), paint: shadow.toPaint()),
      ];
      entry = _CachedShadowGeometry(clipPath: clipPath, layers: layers);
      if (_cache.length >= _maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
    }
    _cache[key] = entry;

    canvas.save();
    canvas.clipPath(entry.clipPath);
    for (final layer in entry.layers) {
      canvas.drawRSuperellipse(layer.rse, layer.paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant ZhixinGlassShadowPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.light != light ||
      oldDelegate.reduceTransparency != reduceTransparency ||
      oldDelegate.subtle != subtle;
}

class _CachedContour {
  const _CachedContour({required this.rse, required this.paint});

  final RSuperellipse rse;
  final Paint paint;
}

class _CachedFallbackGlint {
  const _CachedFallbackGlint({
    required this.bleedRse,
    required this.bleedPaint,
    required this.mainRse,
    required this.mainPaint,
  });

  final RSuperellipse bleedRse;
  final Paint bleedPaint;
  final RSuperellipse mainRse;
  final Paint mainPaint;
}

class _CachedShadowGeometry {
  const _CachedShadowGeometry({required this.clipPath, required this.layers});

  final Path clipPath;
  final List<({RSuperellipse rse, Paint paint})> layers;
}

part of 'zhixin_glass.dart';

// 可交互玻璃的触摸辉光：从手指下面亮起，向整块玻璃扩散，松手后褪去。

/// 触摸辉光的状态：起点、亮度与扩散两条动画。
///
/// 照苹果对可交互玻璃的描述做：按下时玻璃“从内部亮起”，光从指尖下面开始，
/// 铺满整块玻璃；拖动时光跟着手指走；松手后亮度褪去，扩散不倒放。亮度上升
/// 很快（[ZhixinGlassTokens.glowRise]），让按下的那一帧就有反馈；扩散慢一些
/// （[ZhixinGlassTokens.glowSpread]），看得出光在往外走；褪去最慢
/// （[ZhixinGlassTokens.glowFade]），不在抬手的一瞬间整块熄灭。
///
/// 减少动态效果时不扩散、不渐变，按下直接亮到七成，松手直接熄灭。
class ZhixinGlassGlowController {
  ZhixinGlassGlowController({required TickerProvider vsync})
    : _intensity = AnimationController(
        vsync: vsync,
        duration: ZhixinGlassTokens.glowRise,
        reverseDuration: ZhixinGlassTokens.glowFade,
      ),
      _spreadController = AnimationController(
        vsync: vsync,
        duration: ZhixinGlassTokens.glowSpread,
      );

  final AnimationController _intensity;
  final AnimationController _spreadController;
  final ValueNotifier<Offset?> _origin = ValueNotifier<Offset?>(null);
  bool _reduced = false;

  /// 任一项变化都要重画辉光。
  late final Listenable listenable = Listenable.merge([
    _intensity,
    _spreadController,
    _origin,
  ]);

  /// 光的起点，按辉光所在那块玻璃的本地坐标；没按过时为空。
  Offset? get origin => _origin.value;

  /// 当前亮度，0 到 1。
  double get intensity {
    final value = ZhixinGlassTokens.glowIntensityCurve.transform(
      _intensity.value,
    );
    return _reduced ? value * ZhixinGlassTokens.glowReducedIntensity : value;
  }

  /// 当前扩散进度，0 是指尖大小，1 是铺满整块玻璃。
  double get spread =>
      ZhixinGlassTokens.glowSpreadCurve.transform(_spreadController.value);

  /// 是否有光可画。
  bool get visible => _origin.value != null && _intensity.value > 0.002;

  /// 手指落下：光从 [position] 亮起并开始扩散。
  void down(Offset position, {required bool reduceMotion}) {
    _origin.value = position;
    _reduced = reduceMotion;
    if (reduceMotion) {
      _spreadController.value = 1;
      _intensity.value = 1;
      return;
    }
    _spreadController.forward(from: 0);
    _intensity.forward();
  }

  /// 手指移动：光跟着走，亮度与扩散不重来。
  void move(Offset position) {
    if (_origin.value == null) return;
    _origin.value = position;
  }

  /// 手指抬起或手势被取消：亮度褪去，起点留在原处直到完全熄灭。
  void up() {
    if (_reduced) {
      _intensity.value = 0;
      return;
    }
    _intensity.reverse();
  }

  void dispose() {
    _intensity.dispose();
    _spreadController.dispose();
    _origin.dispose();
  }
}

/// 把触摸辉光画在玻璃面上：以指尖为心的径向加色光。
///
/// 画在玻璃面层之上、图标与文字之下；外层的超椭圆裁剪负责收边，这里不再裁。
/// 光按加色叠：浅色玻璃本来就接近白，光只在透出深色内容的地方显出来；深色玻璃
/// 上亮得清楚，亮度因此浅色给得比深色高。
class ZhixinGlassGlowPainter extends CustomPainter {
  ZhixinGlassGlowPainter({required this.glow, required this.light})
    : super(repaint: glow.listenable);

  final ZhixinGlassGlowController glow;
  final bool light;

  /// 光心的峰值强度。
  static double peakFor({required bool light}) =>
      light ? ZhixinGlassTokens.glowPeakLight : ZhixinGlassTokens.glowPeakDark;

  /// 光斑半径：从短边的六成扩到短边与长边一半中较大的那个再大一成，小圆按钮
  /// 很快铺满，长条的底栏只铺到手指两侧各一栏多。
  static double radiusFor(Size size, double spread) {
    final start = size.shortestSide * ZhixinGlassTokens.glowRadiusStart;
    final end = math.max(
      size.shortestSide * ZhixinGlassTokens.glowRadiusEndShort,
      size.longestSide * ZhixinGlassTokens.glowRadiusEndLong,
    );
    return start + (end - start) * spread;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final origin = glow.origin;
    if (origin == null || size.isEmpty || !glow.visible) return;
    final alpha = peakFor(light: light) * glow.intensity;
    if (alpha <= 0.002) return;
    final radius = radiusFor(size, glow.spread);
    final white = const Color(0xFFFFFFFF);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = RadialGradient(
          colors: [
            white.withValues(alpha: alpha),
            white.withValues(alpha: alpha * ZhixinGlassTokens.glowSecondary),
            white.withValues(alpha: 0),
          ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(Rect.fromCircle(center: origin, radius: radius)),
    );
  }

  @override
  bool shouldRepaint(covariant ZhixinGlassGlowPainter oldDelegate) =>
      oldDelegate.glow != glow || oldDelegate.light != light;
}

/// 给一块玻璃接上触摸辉光：自己监听指针，不参与手势竞争。
///
/// [ZhixinLiquidGlass] 的 `interactive` 打开时套在它的内容外面；底栏这类自己就有
/// 指针监听的组件可以直接传一个外部的 [controller]，与透镜共用同一束光。
class ZhixinGlassGlow extends StatefulWidget {
  const ZhixinGlassGlow({
    super.key,
    required this.child,
    this.controller,
    this.enabled = true,
  });

  final Widget child;

  /// 外部的辉光状态；为空时自己建一个并自己监听指针。
  final ZhixinGlassGlowController? controller;
  final bool enabled;

  @override
  State<ZhixinGlassGlow> createState() => _ZhixinGlassGlowState();
}

class _ZhixinGlassGlowState extends State<ZhixinGlassGlow>
    with TickerProviderStateMixin {
  ZhixinGlassGlowController? _own;

  ZhixinGlassGlowController get _glow =>
      widget.controller ?? (_own ??= ZhixinGlassGlowController(vsync: this));

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final glow = _glow;
    final painted = CustomPaint(
      painter: ZhixinGlassGlowPainter(glow: glow, light: context.isLight),
      child: widget.child,
    );
    // 外部给了状态的，指针由外部喂；这里只画。
    if (widget.controller != null || !widget.enabled) return painted;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) =>
          glow.down(event.localPosition, reduceMotion: context.reduceMotion),
      onPointerMove: (event) => glow.move(event.localPosition),
      onPointerUp: (_) => glow.up(),
      onPointerCancel: (_) => glow.up(),
      child: painted,
    );
  }
}

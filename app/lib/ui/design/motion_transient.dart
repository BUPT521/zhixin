part of 'motion.dart';

// 短暂加载指示的最短显示时长。

/// 短暂加载指示的最短显示时长：显示与否由调用方给出，收起由这里推迟。
///
/// 一次读库、一次同步常常只要几十毫秒，指示出现即消失，读起来是画面闪了一下，
/// 而不是“这里已经好了一次”。[builder] 拿到的布尔值为真时立刻显示；它转假时，
/// 若这一刻距显示还不满 [`ZhixinMotion.loadingHold`]，就停满再收起。停留按
/// “从哪里开始显示”计，屏幕上的总时长因此有下限而没有额外的尾巴；停留期间
/// 又转回真值，指示保持原样，连续几次短等待也只闪一下。
///
/// 系统要求减少动态效果时这一档同样生效：它管的是停留时间，不是动画。
class HoldVisible extends StatefulWidget {
  const HoldVisible({
    super.key,
    required this.visible,
    required this.builder,
    this.hold,
  });

  /// 这一刻是否需要显示。
  final bool visible;

  /// 按这一刻是否显示构建内容；内容本身不必关心停留。
  final Widget Function(BuildContext context, bool shown) builder;

  /// 最短显示时长；为空时取 [`ZhixinMotion.loadingHold`]。
  final Duration? hold;

  @override
  State<HoldVisible> createState() => _HoldVisibleState();
}

class _HoldVisibleState extends State<HoldVisible> {
  /// 这一刻内容是否真的显示；首次构建与 [HoldVisible.visible] 一致。
  late bool _shown = widget.visible;

  /// 已经显示满最短时长：之后要不要收起只看调用方给的值。
  bool _held = false;
  Timer? _holdTimer;

  Duration get _hold => widget.hold ?? const ZhixinMotion().loadingHold;

  @override
  void initState() {
    super.initState();
    if (_shown) {
      _startHold();
    } else {
      _held = true;
    }
  }

  void _startHold() {
    _held = false;
    _holdTimer?.cancel();
    _holdTimer = Timer(_hold, () {
      _holdTimer = null;
      _held = true;
      if (!mounted || widget.visible || !_shown) return;
      setState(() => _shown = false);
    });
  }

  @override
  void didUpdateWidget(covariant HoldVisible oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    if (widget.visible) {
      // 已经显示着就不再重新计时：连续几次短等待合并成一次显示。
      if (!_shown) {
        _shown = true;
        _startHold();
      }
      return;
    }
    if (_held) {
      _shown = false;
      return;
    }
    // 还没停满最短时长：到点之后由定时器收起。
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _holdTimer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _shown);
}

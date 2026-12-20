import 'package:flutter/services.dart'
    show SystemChrome, SystemUiMode, SystemUiOverlay;
import 'package:flutter/widgets.dart';

/// 手机横屏时收起顶部状态栏，竖屏与平板保持全面屏（edge-to-edge）。
///
/// 手机横过来只剩三百多点高，状态栏要占去四十点左右，标题栏、页签与输入条
/// 都被挤到一屏里。iPhone 横屏默认就不显示状态栏，这里与之一致：只收顶部，
/// 底部手势条保留，划一下屏幕顶边还能临时看到时间与电量。
///
/// 只看窗口本身的宽高：分屏或小窗里窗口横向但不是全屏时同样按短边判断，
/// 短边达到 [tabletShortestSide] 的平板横屏仍显示状态栏。
class LandscapeSystemBars with WidgetsBindingObserver {
  LandscapeSystemBars._();

  static LandscapeSystemBars? _instance;

  /// 短边不小于这个逻辑尺寸的窗口按平板处理，横屏也不收状态栏。
  static const double tabletShortestSide = 600;

  bool? _hidden;

  /// 在 `runApp` 之前调用一次：按当前窗口定一次系统栏，之后随旋转与窗口尺寸
  /// 变化更新，回到前台时再补一次（部分机型从后台回来会把状态栏放出来）。
  static Future<void> install() async {
    final bars = _instance ??= LandscapeSystemBars._();
    WidgetsBinding.instance.addObserver(bars);
    await bars._apply(force: true);
  }

  /// 当前窗口是否应收起状态栏：横向且短边小于 [tabletShortestSide]。
  static bool shouldHide(Size logicalSize) =>
      logicalSize.width > logicalSize.height &&
      logicalSize.shortestSide < tabletShortestSide;

  @override
  void didChangeMetrics() => _apply();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _apply(force: true);
  }

  /// 收起状态栏之后顶部留白归零，标题栏、搜索框会顶到屏幕上沿；
  /// [LandscapeTopInset] 补回这么一点。
  static const double topInset = 4;

  Future<void> _apply({bool force = false}) async {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null || view.devicePixelRatio <= 0) return;
    final size = view.physicalSize / view.devicePixelRatio;
    if (size.isEmpty) return;
    final hide = shouldHide(size);
    if (!force && hide == _hidden) return;
    _hidden = hide;
    if (hide) {
      await SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: const [SystemUiOverlay.bottom],
      );
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }
}

/// 手机横屏收起状态栏后给顶部补一小段安全区，各页的标题栏与搜索框离屏幕
/// 上沿留出 [LandscapeSystemBars.topInset]，不贴边。
///
/// 只在窗口按 [LandscapeSystemBars.shouldHide] 收起状态栏、且系统给的顶部
/// 安全区为零时生效；刘海落在顶边或状态栏仍在时照系统的值。
class LandscapeTopInset extends StatelessWidget {
  const LandscapeTopInset({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    if (!LandscapeSystemBars.shouldHide(size) || viewPadding.top > 0) {
      return child;
    }
    final media = MediaQuery.of(context);
    const top = LandscapeSystemBars.topInset;
    return MediaQuery(
      data: media.copyWith(
        padding: media.padding.copyWith(top: top),
        viewPadding: viewPadding.copyWith(top: top),
      ),
      child: child,
    );
  }
}

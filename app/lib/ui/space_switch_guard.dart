import 'package:material_ui/material_ui.dart';

/// 把应用根部的空间切换状态送到每条路由的页面子树。
///
/// 返回拦截要注册到具体路由上：`PopScope` 只有在 `ModalRoute` 子树里才会把
/// `canPop` 交给路由，从而作用于系统返回与预测性返回。推送页面的路由由
/// `navigation.dart` 与图片预览各自构造，路由上下文拿不到应用根部状态，所以在
/// `MaterialApp.builder` 里用这个 InheritedWidget 把状态挂到 Navigator 上方，
/// 再由每条路由里的 [SpaceSwitchGuard] 读取并包出 `PopScope`。
class SpaceSwitchScope extends InheritedWidget {
  const SpaceSwitchScope({
    super.key,
    required this.switching,
    required super.child,
  });

  /// 是否正在切换本机空间。
  final bool switching;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SpaceSwitchScope>()
          ?.switching ??
      false;

  @override
  bool updateShouldNotify(SpaceSwitchScope oldWidget) =>
      switching != oldWidget.switching;
}

/// 路由页面的返回拦截门卫：切换空间时禁止返回，平时交回路由自己处理。
///
/// 放在具体路由的页面子树里而不是 Navigator 外层，因为 `PopScope` 需要
/// `ModalRoute` 祖先才能注册，摆在外层不会生效。
class SpaceSwitchGuard extends StatelessWidget {
  const SpaceSwitchGuard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return PopScope(canPop: !SpaceSwitchScope.of(context), child: child);
  }
}

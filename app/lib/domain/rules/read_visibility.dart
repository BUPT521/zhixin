/// 实时读取订阅的可见性：订阅所在的页面或页签是否正在显示。
///
/// 数据层据此决定要不要为表变更发起查询：可见时按原有规则重读，隐藏期间只记
/// 一次失效，重新可见时补读一次。界面把它实现成页签子树的显隐（页签栈给每一
/// 栏挂一份，嵌套的页面再与外层合成），应用服务只负责把它原样传给数据层。
///
/// 这里只用纯 Dart 的监听器，不引用 Flutter 的 `ValueListenable`：数据层与
/// 应用层不依赖界面包，页面给出的任何显隐信号都实现这个接口即可。
abstract interface class ReadVisibility {
  /// 当前是否可见；隐藏时订阅不发起查询。
  bool get value;

  /// 显示状态变化时回调；重复登记同一个回调按接口约定处理，调用方自行去重。
  void addListener(void Function() listener);

  /// 退订显示状态变化；订阅结束时必须调用，避免页面已经退订还收到通知。
  void removeListener(void Function() listener);
}

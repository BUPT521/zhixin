import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../platform/theme_preference_store.dart';
import 'theme.dart';

/// 当前外观或主题色与保存动作；MaterialApp 监听它，设置页与引导页通过
/// [select] 修改。
///
/// 设置页与启动装配共用同一个实例，所以改完外观或主题色不必重启。
class ThemePreferenceController<T extends Enum> extends ValueNotifier<T> {
  ThemePreferenceController(super.initial, {this.store});

  final ThemePreferenceStore? store;

  /// 已经选中、仍在写文件或等待动效的那一档。
  T? _pending;
  T? _saved;
  int _selection = 0;
  Timer? _timer;
  bool _disposed = false;

  /// 构建深浅色控制器，未传存储时只更新内存状态。
  static ThemePreferenceController<ThemeMode> mode({
    ThemeMode initial = ThemeMode.system,
    ThemePreferenceStore? store,
  }) => ThemePreferenceController<ThemeMode>(initial, store: store);

  /// 构建主题色控制器，未传存储时只更新内存状态。
  static ThemePreferenceController<ZhixinAccent> accent({
    ZhixinAccent initial = kDefaultAccent,
    ThemePreferenceStore? store,
  }) => ThemePreferenceController<ZhixinAccent>(initial, store: store);

  /// 启动前读一次，外观在第一帧就生效；文件缺失或内容不认识时跟随系统。
  static Future<ThemePreferenceController<ThemeMode>> loadMode(
    ThemePreferenceStore store,
  ) async {
    final stored = await store.read();
    return mode(initial: _parseMode(stored), store: store);
  }

  /// 启动前读一次，主题色在第一帧就生效；读不到或名称不认识时回到默认蓝色。
  static Future<ThemePreferenceController<ZhixinAccent>> loadAccent(
    ThemePreferenceStore store,
  ) async {
    final stored = await store.read();
    return accent(initial: ZhixinAccent.parse(stored), store: store);
  }

  /// 先写文件再换状态，写失败时保持原样，由调用方提示。
  ///
  /// [delay] 用于深浅色与主题色：换主题要重建整棵树，那一帧比别的帧重，和点选
  /// 之后的滑块落位、按下回弹挤在一起就能看出卡。传一段时长进来，等这几下动效
  /// 走完再换值，界面在点选那一刻先换选中态。写文件仍在点选时就开始，迟到的
  /// 只有内存里的值，等待期间应用退出也不丢这次选择。
  ///
  /// 有等待时本方法在文件写完就返回，不等延迟走完；等待期间再选一档，上一次
  /// 没到点的值直接作废，只换最后选的那一档。
  Future<void> select(T next, {Duration delay = Duration.zero}) async {
    if (_disposed || next == _pending) return;
    if (next == value && _pending == null) return;
    _timer?.cancel();
    _timer = null;
    _pending = next;
    final selection = ++_selection;
    try {
      await store?.write(next.name);
    } catch (_) {
      // 旧选择的失败不能让设置页撤回新选择。
      if (_disposed || selection != _selection) return;
      _pending = null;
      _apply(_saved ?? value);
      rethrow;
    }
    // AtomicFile 按路径依次写入。即使上一档尚未显示，它也可能是最后成功保存的值。
    _saved = next;
    if (_disposed || selection != _selection) return;
    if (delay <= Duration.zero) {
      _pending = null;
      _apply(next);
      return;
    }
    _timer = Timer(delay, () {
      _timer = null;
      _pending = null;
      _apply(next);
    });
  }

  void _apply(T next) {
    if (_disposed || value == next) return;
    value = next;
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  static ThemeMode _parseMode(String? stored) {
    for (final mode in ThemeMode.values) {
      if (mode.name == stored) return mode;
    }
    return ThemeMode.system;
  }
}

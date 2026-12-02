import 'package:material_ui/material_ui.dart';

import '../platform/theme_preference_store.dart';
import 'theme.dart';

/// 当前外观或主题色与保存动作；MaterialApp 监听它，设置页与引导页通过
/// [select] 修改。
///
/// 设置页与启动装配共用同一个实例，所以改完外观或主题色不必重启。
class ThemePreferenceController<T extends Enum> extends ValueNotifier<T> {
  ThemePreferenceController(super.initial, {this.store});

  final ThemePreferenceStore? store;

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
  Future<void> select(T next) async {
    if (next == value) return;
    await store?.write(next.name);
    value = next;
  }

  static ThemeMode _parseMode(String? stored) {
    for (final mode in ThemeMode.values) {
      if (mode.name == stored) return mode;
    }
    return ThemeMode.system;
  }
}

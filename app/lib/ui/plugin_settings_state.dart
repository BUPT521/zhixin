import 'package:flutter/widgets.dart';

import '../app_scope.dart';
import '../application/prefetch_service.dart';
import 'data_version_watcher.dart';

/// 插件与人格两页共用的首读与重读：进入“我的”时已经读过同一份 `app_meta`，
/// 预读结果覆盖首屏时不再读一次运行时；数据版本变化时重读。
///
/// 两页原先各写一份 `_started`、`didChangeDependencies` 与
/// `onDataVersionChanged`，预读判断与重读时机容易分叉；现在只留这一处。
abstract class PluginSettingsState<T extends StatefulWidget> extends State<T>
    with DataVersionWatcher<T> {
  /// 首屏是否还在读；预读结果已经填过时在挂载时直接置为假。
  bool loading = true;

  bool _started = false;

  /// 读一次插件运行时；页面自己更新 [loading] 与失败说明。
  Future<void> load();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final scope = AppScope.of(context);
    watchDataVersion(scope.dataVersion);
    // 进入“我的”时已经加载过同一份 app_meta，打开直接用。
    if (scope.prefetch.peek<bool>(PrefetchKey.pluginSettings) == true) {
      loading = false;
      return;
    }
    load();
  }

  @override
  void onDataVersionChanged() {
    load();
  }
}

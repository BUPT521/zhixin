import 'package:flutter/widgets.dart';

import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_toast.dart';

/// 设置页与开发者页面的一段操作：结果挂在触发它的那一段卡片下方，长页里也能就近看到。
enum SettingsArea {
  model,
  developer,
  learning,
  appearance,
  updates,
  diagnostics,
  danger,
}

/// 一段操作用来解释当前状态的说明：失败用错误描边，正在进行的步骤用中性说明。
///
/// 一次性的结果不进这里，见 [showToast]。
class SettingsResult {
  const SettingsResult(this.message, {this.tone = NoticeTone.failure});

  final String message;
  final NoticeTone tone;
}

/// 设置页的提示状态：每段操作的失败说明、正在进行的步骤与首读失败的说明。
///
/// 页面只调用 [report]、[clear] 与 [setLoadFailure]，读 [loadFailure] 与
/// [widgetFor]；呈现统一交给 [InlineNotice]。
class SettingsNotices extends ChangeNotifier {
  final Map<SettingsArea, SettingsResult> _results = {};
  String? _loadFailure;

  /// 第一次读取设置项失败时的说明；重新订阅之后清除。
  String? get loadFailure => _loadFailure;

  /// 某一段操作现在有没有说明；测试与页面据此决定留不留空位。
  bool has(SettingsArea area) => _results.containsKey(area);

  /// 记下某一段操作的说明，替换该段上一次的说明。
  void report(
    SettingsArea area,
    String message, {
    NoticeTone tone = NoticeTone.failure,
  }) {
    _results[area] = SettingsResult(message, tone: tone);
    notifyListeners();
  }

  /// 撤掉某一段操作的说明；下一次操作之前不再显示。
  void clear(SettingsArea area) {
    if (_results.remove(area) == null) return;
    notifyListeners();
  }

  void setLoadFailure(String message) {
    if (_loadFailure == message) return;
    _loadFailure = message;
    notifyListeners();
  }

  void clearLoadFailure() {
    if (_loadFailure == null) return;
    _loadFailure = null;
    notifyListeners();
  }

  /// 一次操作的结果：失败留在触发它的那一段卡片下方，成功清掉旧说明并给一句短提示。
  ///
  /// 设置页与开发者页原先各写一份同样的判断，两页的成功与失败路径因此容易分叉；
  /// 现在只在这里决定结果落在哪里。
  void reportResult(
    BuildContext context,
    SettingsArea area,
    String message, {
    bool failed = false,
  }) {
    if (failed) {
      report(area, message);
      return;
    }
    clear(area);
    showToast(context, message);
  }

  /// 某一段操作的说明控件；没有说明时为空。
  Widget? widgetFor(SettingsArea area) {
    final result = _results[area];
    if (result == null) return null;
    return InlineNotice(message: result.message, tone: result.tone);
  }

  /// 一段操作的结果控件：与触发它的那张卡片之间留一档，失败时才有的描边说明
  /// 不会贴住触发操作的控件；成功的一行小字同样与卡片分开。
  ///
  /// 设置页与开发者页原先各写一份同样的 Padding，这里只留一处。
  Widget? resultFor(BuildContext context, SettingsArea area) {
    final result = widgetFor(area);
    if (result == null) return null;
    return Padding(
      padding: EdgeInsets.only(top: context.zhixin.space.sm),
      child: result,
    );
  }
}

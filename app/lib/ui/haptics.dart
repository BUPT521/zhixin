import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueChanged, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

/// 应用内统一的触觉反馈语言，参考 iOS HIG 的克制原则：
/// 触觉只用来确认明确的交互动作，与视觉变化同步触发，不做无故震动。
///
/// 仅在移动触屏平台（iOS / Android）生效；桌面端与不支持触觉的设备静默跳过。
abstract final class ZhixinHaptics {
  static bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// 轻微“咔哒”感：用于底栏切换、分段切换、开关拨动、滚轮选择。
  static void selection() {
    if (!_supported) return;
    unawaited(_safe(HapticFeedback.selectionClick));
  }

  /// 轻碰撞反馈：用于面板弹出、撤销回执成功、拍题/框选确认。
  static void light() {
    if (!_supported) return;
    unawaited(_safe(HapticFeedback.lightImpact));
  }

  /// 中等碰撞反馈：用于打卡完成、提交作答、云同步完成。
  static void medium() {
    if (!_supported) return;
    unawaited(_safe(HapticFeedback.mediumImpact));
  }

  /// 警示反馈：用于破坏性/危险确认操作（如清空记录、删除记忆）。
  static void warning() {
    if (!_supported) return;
    unawaited(_safe(HapticFeedback.heavyImpact));
  }

  static Future<void> _safe(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      // 个别设备或测试通道未注册触觉插件时静默降级，不打断交互。
    }
  }
}

/// 开关与勾选框的切换回调：先给一次轻触反馈，再交给调用方。
///
/// 两个控件原先各包一层同样的闭包；传进来的回调为空时原样返回空，控件照旧
/// 显示为不可更改。
ValueChanged<bool>? withSelectionFeedback(ValueChanged<bool>? onChange) {
  if (onChange == null) return null;
  return (value) {
    ZhixinHaptics.selection();
    onChange(value);
  };
}

import '../domain/rules/time_policy.dart';

/// 时间口径的唯一持有者。
///
/// 1.0.0 取消每日截止小时设置（ADR-0154），归属日统一按设备本地自然日从零点
/// 起算；[refresh] 保留为空操作，兼容启动与撤销后统一调用的位置。
class TimePolicyController {
  TimePolicyController({required this.clock, this.onChanged});

  final Clock clock;

  /// 数据代次推进后的通知动作；当前口径固定，保留给调用方复用。
  final void Function()? onChanged;

  /// 归属日截止小时；取消设置后固定为零点的默认值。
  int get cutoffHour => defaultDayCutoffHour;

  /// 当前时间口径；每次读取按固定归属日构造，服务不缓存旧口径。
  TimePolicy get policy => TimePolicy(clock: clock, cutoffHour: cutoffHour);

  Future<void> refresh() async {}
}

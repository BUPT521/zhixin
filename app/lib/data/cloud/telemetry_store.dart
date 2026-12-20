import 'dart:math';

import 'package:path/path.dart' as p;

import '../atomic_file.dart';

/// 功能统计的白名单与客户端编号（ADR-0138、ADR-0139）；服务端和文档使用同一组
/// 字符串，功能位名称按 ADR-0154 与服务端同步为 `library` 与 `todo`。
const List<String> telemetryFeatureIds = [
  'library',
  'search',
  'ai_chat',
  'todo',
  'materials',
  'memory',
  'sync_backup',
  'import_export',
];

/// 隐私上报的本机状态（ADR-0019、ADR-0154 决定 4）：安装标识、上次上报的日期、
/// 首次说明是否看过，以及一个统一的用户开关。
///
/// 开关同时决定匿名使用统计与崩溃与诊断上报（GlitchTip）：打开之后两件事都发，
/// 关闭之后都不发。首次同意对话框与设置页默认关闭，内测包与公开包同一口径，
/// 取代 ADR-0130 的内测包默认开启与两个分立开关。
///
/// 文件写在应用私有目录，不进入数据库、数据包与整库备份：安装标识属于这台设备
/// 的安装，换机或恢复备份之后应当重新生成，而不是沿用别的设备或另一次安装的
/// 标识。卸载应用或清空应用数据时文件一起删除。
///
/// 读写走 [AtomicJsonFile]：先写临时文件再改名，同一文件上的读改写排队，写一半
/// 崩掉不会留下半份 JSON，两个动作同时改也不会互相覆盖。
class TelemetryStore {
  const TelemetryStore({required this.filesDir});

  final String filesDir;

  static const String fileName = 'telemetry.json';

  String get path => p.join(filesDir, fileName);

  AtomicJsonFile get _file => AtomicJsonFile(path);

  /// 读一次全部状态；文件不存在、内容损坏或读不出来时按空状态处理，下一次写入
  /// 会重新生成文件。统计是附加信息，不值得因为它报错打断启动。
  Future<Map<String, Object?>> read() => _file.read();

  /// 安装标识：首次读取时生成 32 位十六进制并保存。只含随机数，不含设备编号、
  /// 账号、IP 或任何学习内容；上报时服务端只保存它的 HMAC-SHA256。
  ///
  /// 已经有了就直接返回，不重写文件；需要生成时才排进队列，队列里再确认一次，
  /// 两个调用同时走到这里时也只会生成一个。
  Future<String> installId() async {
    final existing = (await read())['install_id'];
    if (existing is String && existing.length >= 16) return existing;
    return _file.updateAndGet((data) {
      final raced = data['install_id'];
      if (raced is String && raced.length >= 16) return raced;
      final created = _randomHex(16);
      data['install_id'] = created;
      return created;
    });
  }

  /// 是否允许匿名统计与崩溃与诊断上报，默认关闭。
  ///
  /// 用户打开之后才上报，关掉之后立即停止，已经上报的记录保留。
  Future<bool> enabled() async => (await read())['enabled'] == true;

  Future<void> setEnabled(bool value) => _file.update((data) {
    data['enabled'] = value;
  });

  /// 上次成功上报时服务端采用的自然日；只用于诊断与本机核对，不靠设备日期
  /// 判断是否进入新的一天。
  Future<String?> lastReportDay() async {
    final value = (await read())['last_report_day'];
    return value is String && value.isNotEmpty ? value : null;
  }

  /// 上次成功上报时换算到本机时钟的自然日截止时刻，毫秒时间戳。服务端只回传
  /// 自然日与剩余秒数，避免设备时钟或时区不同把日期算错。
  Future<int?> lastReportDayEndsAtMs() async {
    final value = (await read())['last_report_day_ends_at'];
    return value is int ? value : null;
  }

  Future<void> setLastReport({required String day, required int dayEndsAtMs}) =>
      _file.update((data) {
        data['last_report_day'] = day;
        data['last_report_day_ends_at'] = dayEndsAtMs;
      });

  /// 当天用过的功能编号集合；日期不同按空集合处理，不把昨天的功能算到今天。
  Future<Set<String>> usedFeatures(String day) async {
    final data = await read();
    if (data['feature_day'] != day) return <String>{};
    return _featureSet(data['features']);
  }

  /// 当天尚未成功发送的功能编号；用于活跃上报成功后只补新出现的功能位。
  Future<Set<String>> unreportedFeatures(String day) async {
    final data = await read();
    if (data['feature_day'] != day) return <String>{};
    final used = _featureSet(data['features']);
    if (data['reported_feature_day'] != day) return used;
    return used.difference(_featureSet(data['reported_features']));
  }

  /// 记下当天真正用过的一项功能；返回是否新出现。只保存白名单枚举，不保存
  /// 次数、顺序、时间或任何学习内容。
  Future<bool> recordFeature(String day, String feature) async {
    if (!telemetryFeatureIds.contains(feature)) return false;
    var added = false;
    await _file.update((data) {
      if (data['feature_day'] != day) {
        data['feature_day'] = day;
        data['features'] = <String>[];
        data['reported_feature_day'] = null;
        data['reported_features'] = <String>[];
      }
      final used = _featureSet(data['features']);
      if (used.add(feature)) {
        data['features'] = _orderedFeatures(used);
        added = true;
      }
    });
    return added;
  }

  /// 成功上报之后只记录这次实际发送过的功能位；请求进行期间新记录的功能不会
  /// 被误标为已发送，下一次仍会补报。
  Future<void> markFeaturesReported(String day, Set<String> features) =>
      _file.update((data) {
        if (data['feature_day'] != day || features.isEmpty) return;
        if (data['reported_feature_day'] != day) {
          data['reported_feature_day'] = day;
          data['reported_features'] = <String>[];
        }
        final reported = _featureSet(data['reported_features'])
          ..addAll(features);
        data['reported_features'] = _orderedFeatures(reported);
      });

  /// 首次使用的说明是否已经看过；没看过之前不上报，见 [ActiveReportService]。
  Future<bool> noticeSeen() async => (await read())['notice_seen'] == true;

  Future<void> markNoticeSeen() => _file.update((data) {
    data['notice_seen'] = true;
  });

  /// 一次写回首次说明与匿名统计开关，避免连写两次文件。
  Future<void> saveNotice({required bool enabled}) => _file.update((data) {
    data['enabled'] = enabled;
    data['notice_seen'] = true;
  });

  static String _randomHex(int bytes) {
    final random = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static Set<String> _featureSet(Object? raw) {
    final out = <String>{};
    if (raw is List) {
      for (final value in raw) {
        if (value is String && telemetryFeatureIds.contains(value)) {
          out.add(value);
        }
      }
    }
    return out;
  }

  static List<String> _orderedFeatures(Set<String> present) => [
    for (final feature in telemetryFeatureIds)
      if (present.contains(feature)) feature,
  ];
}

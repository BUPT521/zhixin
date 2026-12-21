import 'dart:async';

import '../data/cloud/server_client.dart';
import '../data/cloud/telemetry_store.dart';
import '../data/diagnostics/crash_log.dart';

/// 隐私上报（ADR-0019、ADR-0138、ADR-0139、ADR-0154 决定 4）：一个用户开关
/// 同时控制匿名使用统计与崩溃与诊断上报（GlitchTip），默认关闭。
///
/// 打开时登录与未登录设备每天最多一次活跃上报，带随机安装标识、应用版本、
/// 平台与当天进入过功能入口的功能位。各次启动由组合根按同一个开关决定是否
/// 初始化 Sentry，设置页与首次同意对话框改动开关时同步 [CrashLog.reportEnabled]。
/// 未登录设备写入匿名安装活跃与全设备日活，登录设备只写入全设备日活；登录
/// 账号活跃仍由服务端按请求日期统计，不写入遥测。
///
/// 功能位只在本机按自然日记“今天用过”的枚举集合，不记次数、顺序、时长、内容
/// 或页面路径。活跃上报成功一次后当天不再发；当天稍后新增功能位时，只把尚未
/// 发送的增量发给功能接口。所有失败静默重试一次，仍失败只写本机诊断记录，
/// 不打断使用、不弹提示。
///
/// 是否已经报过当天活跃按服务端成功响应回传的自然日与剩余时间判断；设备
/// 时区或日期与服务端不同时，不按本机日期跳过或重复发送。
class ActiveReportService {
  ActiveReportService({
    required this.store,
    required this.signedIn,
    required this.serverBaseUrl,
    required this.crashLog,
    required this.appVersion,
    required this.platform,
    DateTime Function()? clock,
    this.clientFactory,
    this.retryDelay = const Duration(seconds: 3),
    bool Function()? networkAllowed,
  }) : _clock = clock ?? DateTime.now,
       _allowNetwork = networkAllowed;

  final TelemetryStore store;

  /// 当前是否有登录账号；决定走登录设备的全设备日活接口还是未登录设备的
  /// 匿名活跃接口，登录状态本身不写入遥测。
  final Future<bool> Function() signedIn;

  /// 当前知新服务地址；匿名上报也发到同一个实例。
  final Future<String> Function() serverBaseUrl;

  final CrashLog crashLog;
  final String appVersion;
  final String Function() platform;
  final DateTime Function() _clock;
  final ServerClientFactory? clientFactory;
  final bool Function()? _allowNetwork;
  Future<void>? _inFlight;
  bool _reportAgain = false;
  Future<void>? _pendingNotice;

  bool get _canUseNetwork => _allowNetwork?.call() ?? true;

  /// 失败之后重试一次之前的等待；测试传零，避免真的等。
  final Duration retryDelay;

  /// 申请一次上报：满足条件时，不论登录与否都发一次当天的活跃；同一天活跃
  /// 成功过就不再发活跃，当天新出现的功能位只补报尚未发送的增量。
  ///
  /// 由启动流程在首帧之后的空闲任务里调用；所有失败都在这里收住，只写诊断，
  /// 不向界面抛错。
  Future<void> reportIfDue() {
    if (!_canUseNetwork) return Future<void>.value();
    final running = _inFlight;
    if (running != null) {
      // 请求进行期间新增功能位或再次触发时，本轮成功后还要检查是否有待补发项。
      _reportAgain = true;
      return running;
    }
    final completer = Completer<void>();
    _inFlight = completer.future;
    unawaited(_drainReports(completer));
    return completer.future;
  }

  Future<void> _drainReports(Completer<void> completer) async {
    try {
      var ok = true;
      while (ok && _canUseNetwork) {
        _reportAgain = false;
        ok = await _reportIfDueNow();
        if (!_reportAgain) break;
      }
      completer.complete();
    } catch (error, stack) {
      completer.completeError(error, stack);
    } finally {
      _inFlight = null;
    }
  }

  Future<void> _awaitPendingNotice() async {
    final pending = _pendingNotice;
    if (pending == null) return;
    try {
      await pending;
    } catch (_) {
      // 落盘失败在写入调用方或下次读取时处理，这里只保证读到最新尝试之后的状态。
    }
  }

  Future<bool> _reportIfDueNow() async {
    try {
      if (!_canUseNetwork) return true;
      await _awaitPendingNotice();
      if (!await store.enabled()) return true;
      // 首次使用的说明看过之前不采集，避免用户还没被告知就开始上报。
      if (!await store.noticeSeen()) return true;
      final now = _clock();
      final localDay = _dayOf(now);
      final endsAtMs = await store.lastReportDayEndsAtMs();
      final reportedToday =
          endsAtMs != null && now.millisecondsSinceEpoch < endsAtMs;
      if (!reportedToday) {
        final signedInAtStart = await signedIn();
        final features = await store.usedFeatures(localDay);
        if (!_canUseNetwork ||
            !await store.enabled() ||
            !await store.noticeSeen() ||
            await signedIn() != signedInAtStart) {
          return true;
        }
        final installId = await store.installId();
        final base = await serverBaseUrl();
        if (!_canUseNetwork ||
            !await store.enabled() ||
            !await store.noticeSeen() ||
            await signedIn() != signedInAtStart) {
          return true;
        }
        final receipt = await withServerClient(
          base,
          (client) => _sendWithRetry(
            () => signedInAtStart
                ? client.reportDevice(
                    installId: installId,
                    appVersion: appVersion,
                    platform: platform(),
                    features: features.toList(),
                  )
                : client.reportActive(
                    installId: installId,
                    appVersion: appVersion,
                    platform: platform(),
                    features: features.toList(),
                  ),
            () async =>
                _canUseNetwork &&
                await store.enabled() &&
                await store.noticeSeen() &&
                await signedIn() == signedInAtStart,
          ),
          clientFactory: clientFactory,
          disposeProvided: true,
        );
        await store.setLastReport(
          day: receipt?.day ?? localDay,
          dayEndsAtMs:
              now.millisecondsSinceEpoch +
              (receipt?.remaining.inMilliseconds ??
                  _nextLocalMidnightMs(now) - now.millisecondsSinceEpoch),
        );
        await store.markFeaturesReported(localDay, features);
        return true;
      }

      final pending = await store.unreportedFeatures(localDay);
      if (pending.isEmpty) return true;
      final installId = await store.installId();
      final base = await serverBaseUrl();
      if (!_canUseNetwork ||
          !await store.enabled() ||
          !await store.noticeSeen()) {
        return true;
      }
      await withServerClient(
        base,
        (client) => _sendWithRetry(
          () => client.reportFeatures(
            installId: installId,
            features: pending.toList(),
          ),
          () async =>
              _canUseNetwork &&
              await store.enabled() &&
              await store.noticeSeen(),
        ),
        clientFactory: clientFactory,
        disposeProvided: true,
      );
      await store.markFeaturesReported(localDay, pending);
      return true;
    } catch (error, stack) {
      crashLog.record(error, stack, kind: 'telemetry_report');
      return false;
    }
  }

  /// 一次失败之后静默重试一次；仍失败时原样上抛，由 [reportIfDue] 记诊断。
  Future<T> _sendWithRetry<T>(
    Future<T> Function() post,
    Future<bool> Function() allowed,
  ) async {
    try {
      return await post();
    } catch (error, stack) {
      await Future<void>.delayed(retryDelay);
      // 等待重试期间同意状态变了：这次上报不算成功，不能记成当天已经上报。
      if (!await allowed()) Error.throwWithStackTrace(error, stack);
      return post();
    }
  }

  /// 进入功能入口时调用：只记下当天的一个功能位；统计关闭、首次说明没看过或
  /// 未同意当前须知时不记录也不发送。失败只写本机诊断，不阻塞界面。
  Future<void> recordFeature(String feature) async {
    try {
      if (!_canUseNetwork) return;
      await _awaitPendingNotice();
      if (!await store.enabled() || !await store.noticeSeen()) return;
      final changed = await store.recordFeature(_dayOf(_clock()), feature);
      if (changed) unawaited(reportIfDue());
    } catch (error, stack) {
      crashLog.record(error, stack, kind: 'telemetry_feature');
    }
  }

  /// 设置页的统一开关：同时控制匿名统计与崩溃与诊断上报。
  ///
  /// 写入文件成功后同步 [CrashLog.reportEnabled]；写失败时把它恢复原值并把异常
  /// 交给页面。打开时立刻尝试一次上报，用户不必等到下次启动。
  Future<void> setEnabled(bool value) async {
    final previous = CrashLog.reportEnabled;
    CrashLog.reportEnabled = value;
    try {
      await store.setEnabled(value);
    } catch (_) {
      CrashLog.reportEnabled = previous;
      rethrow;
    }
    if (value) unawaited(reportIfDue());
  }

  Future<bool> enabled() async {
    await _awaitPendingNotice();
    return store.enabled();
  }

  Future<bool> noticeSeen() async {
    await _awaitPendingNotice();
    return store.noticeSeen();
  }

  /// 首次说明与同意对话框的选择结果：记住说明看过，并按用户的选择决定是否上报。
  ///
  /// [report] 为假时只写开关与“说明已看过”，不发这次请求：首次启动引导在第一
  /// 步就把这两项写下来，但真正的上报要等引导走完、进入首页之后才发出，见
  /// ADR-0077。弹窗或设置页的调用方保持默认真，选择保持开启时当场尝试一次；
  /// 等待这次请求不会挡住用户操作。
  Future<void> completeNotice({
    required bool enabled,
    bool report = true,
  }) async {
    final previous = CrashLog.reportEnabled;
    final save = store.saveNotice(enabled: enabled);
    _pendingNotice = save;
    try {
      await save;
    } catch (_) {
      CrashLog.reportEnabled = previous;
      rethrow;
    } finally {
      if (identical(_pendingNotice, save)) _pendingNotice = null;
    }
    CrashLog.reportEnabled = enabled;
    if (enabled && report) await reportIfDue();
  }

  static String _dayOf(DateTime now) {
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return '${now.year}-$month-$day';
  }

  static int _nextLocalMidnightMs(DateTime now) =>
      (now.isUtc
              ? DateTime.utc(now.year, now.month, now.day + 1)
              : DateTime(now.year, now.month, now.day + 1))
          .millisecondsSinceEpoch;
}

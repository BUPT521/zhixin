import 'dart:async';
import 'dart:io';

import '../data/cloud/server_client.dart';
import '../data/cloud/telemetry_store.dart';
import '../data/diagnostics/crash_log.dart';

/// 不登录时的匿名活跃上报（ADR-0019）：每天最多一次，只有随机安装标识、应用
/// 版本与平台，不含学习内容。
///
/// 登录之后的活跃由服务端按请求日期统计，这里直接跳过，避免同一台设备算两次。
/// 上报在启动之后的空闲任务里发出，失败静默重试一次，仍失败只写本机诊断记录，
/// 不打断使用、不弹提示。
class ActiveReportService {
  ActiveReportService({
    required this.store,
    required this.signedIn,
    required this.serverBaseUrl,
    required this.crashLog,
    required this.appVersion,
    DateTime Function()? clock,
    this.clientFactory,
    this.retryDelay = const Duration(seconds: 3),
    bool Function()? networkAllowed,
  }) : _clock = clock ?? DateTime.now,
       _allowNetwork = networkAllowed;

  final TelemetryStore store;

  /// 当前是否有登录账号；有账号时服务端已经按请求日期统计活跃。
  final Future<bool> Function() signedIn;

  /// 当前知新服务地址；匿名上报也发到同一个实例。
  final Future<String> Function() serverBaseUrl;

  final CrashLog crashLog;
  final String appVersion;
  final DateTime Function() _clock;
  final ServerClientFactory? clientFactory;
  final bool Function()? _allowNetwork;
  Future<void>? _inFlight;
  Future<void>? _pendingNotice;

  bool get _canUseNetwork => _allowNetwork?.call() ?? true;

  /// 失败之后重试一次之前的等待；测试传零，避免真的等。
  final Duration retryDelay;

  /// 申请一次上报：满足条件时发一次请求，同一天成功过就不再发。
  ///
  /// 由启动流程在首帧之后的空闲任务里调用；所有失败都在这里收住，只写诊断，
  /// 不向界面抛错。
  Future<void> reportIfDue() {
    if (!_canUseNetwork) return Future<void>.value();
    final running = _inFlight;
    if (running != null) return running;
    final future = _reportIfDueNow().whenComplete(() => _inFlight = null);
    _inFlight = future;
    return future;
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

  Future<void> _reportIfDueNow() async {
    try {
      if (!_canUseNetwork) return;
      await _awaitPendingNotice();
      if (!await store.enabled()) return;
      // 首次使用的说明看过之前不采集，避免用户还没被告知就开始上报。
      if (!await store.noticeSeen()) return;
      if (await signedIn()) return;
      final day = _dayOf(_clock());
      if (await store.lastReportDay() == day) return;
      final installId = await store.installId();
      if (!_canUseNetwork) return;
      final base = await serverBaseUrl();
      if (!await store.enabled() || await signedIn() || !_canUseNetwork) return;
      await withServerClient(
        base,
        (client) => _send(client, installId),
        clientFactory: clientFactory,
        disposeProvided: true,
      );
      await store.setLastReportDay(day);
    } catch (error, stack) {
      crashLog.record(error, stack, kind: 'telemetry_report', report: false);
    }
  }

  /// 一次失败之后静默重试一次；仍失败时原样上抛，由 [reportIfDue] 记诊断。
  Future<void> _send(ServerClient client, String installId) async {
    try {
      await _post(client, installId);
    } catch (error, stack) {
      await Future<void>.delayed(retryDelay);
      if (!await store.enabled() || await signedIn() || !_canUseNetwork) {
        // 等待重试期间同意状态变了：这次上报不算成功，不能记成当天已经上报。
        Error.throwWithStackTrace(error, stack);
      }
      await _post(client, installId);
    }
  }

  Future<void> _post(ServerClient client, String installId) =>
      client.reportActive(
        installId: installId,
        appVersion: appVersion,
        platform: _platform(),
      );

  /// 设置页的开关；打开时立刻尝试一次，用户不必等到下次启动。
  Future<void> setEnabled(bool value) async {
    await store.setEnabled(value);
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

  /// 首次说明的选择结果：记住说明看过，并按用户的选择决定是否上报。
  ///
  /// [report] 为假时只写开关与“说明已看过”，不发这次请求：首次启动引导在第一
  /// 步就把这两项写下来，但真正的上报要等引导走完、进入首页之后才发出，见
  /// ADR-0077。弹窗或设置页的调用方保持默认真，选择保持开启时当场尝试一次；
  /// 等待这次请求不会挡住用户操作。
  Future<void> completeNotice({
    required bool enabled,
    bool report = true,
  }) async {
    final save = store.saveNotice(enabled: enabled);
    _pendingNotice = save;
    try {
      await save;
    } finally {
      if (identical(_pendingNotice, save)) _pendingNotice = null;
    }
    if (enabled && report) await reportIfDue();
  }

  static String _platform() =>
      Platform.isAndroid ? 'android' : Platform.operatingSystem;

  static String _dayOf(DateTime now) {
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return '${now.year}-$month-$day';
  }
}

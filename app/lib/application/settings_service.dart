import '../ai/ai_chat_service.dart';
import '../ai/llm_config.dart';
import '../data/backup/data_package_service.dart';
import '../data/db/write_transactions.dart';
import '../data/diagnostics/crash_log.dart';
import '../data/repository/settings_repository.dart';
import '../domain/models/result.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/day_key.dart';
import '../domain/rules/time_policy.dart';
import 'crash_reporting.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';

/// 设置页从库里读到的设置项：每日截止小时与拍照方式。
class SettingsView {
  const SettingsView({required this.cutoffHour, required this.useSystemCamera});

  final int cutoffHour;
  final bool useSystemCamera;
}

/// 设置页读写：模型配置、本地导出恢复、数据清空、崩溃开关与每日截止小时。
class SettingsService {
  SettingsService({
    required this.settings,
    required this.transactions,
    required this.llmStore,
    required this.ai,
    required this.runtime,
    required this.timePolicy,
    required this.packages,
    required this.diagnostics,
    this.crashReportingDefault = true,
    this.authorizeConfig,
    this.onResetAllData,
  });

  final SettingsRepository settings;
  final WriteTransactions transactions;
  final LlmConfigStore llmStore;
  final AiChatService ai;
  final ServiceRuntime runtime;
  final Future<LlmConfig> Function(LlmConfig config)? authorizeConfig;
  final TimePolicyController timePolicy;

  /// `.zhixin.zip` 本地整库备份导出与恢复（ADR-0120）。
  final DataPackageService packages;

  /// 清空当前本机学习数据的回调；由应用根装配传入，未注入时为空操作。
  final Future<void> Function()? onResetAllData;

  final CrashReportingSwitch diagnostics;
  final bool crashReportingDefault;

  /// 拍照方式的设置键；值为 `'1'` 表示使用系统相机。
  static const String systemCameraKey = 'capture_system_camera';

  Future<Result<LlmConfig?>> config() => llmStore.read();

  Future<void> saveConfig(LlmConfig config) async {
    await (authorizeConfig?.call(config) ?? Future.value(config));
    await llmStore.save(config);
  }

  Future<void> clearConfig() async {
    await llmStore.clear();
  }

  Future<Duration> testConfig(LlmConfig config) async {
    final prepared =
        await (authorizeConfig?.call(config) ?? Future.value(config));
    return ai.test(prepared);
  }

  Future<int> cutoffHour() async =>
      requireDayCutoffHour(await settings.cutoffHour() ?? defaultDayCutoffHour);

  Future<WriteResult> saveCutoffHour(int hour) async {
    requireDayCutoffHour(hour);
    final result = await transactions.run((txn) async {
      await settings.setCutoffHour(hour, runtime.policy.now, transaction: txn);
      return txn.result();
    });
    await timePolicy.refresh();
    return result;
  }

  Future<bool> useSystemCamera() async =>
      await settings.metadata(systemCameraKey) == '1';

  Stream<SettingsView> watchSettings() => runtime.watch(
    tables: ScreenTables.settings,
    read: () async => SettingsView(
      cutoffHour: await cutoffHour(),
      useSystemCamera: await useSystemCamera(),
    ),
  );

  Future<WriteResult> setUseSystemCamera(bool value) =>
      transactions.run((txn) async {
        await settings.setMetadata(
          systemCameraKey,
          value ? '1' : '0',
          runtime.policy.now,
          transaction: txn,
        );
        return txn.result();
      });

  Future<bool> crashReporting() async {
    final enabled = await diagnostics.read(fallback: crashReportingDefault);
    CrashLog.reportEnabled = enabled;
    return enabled;
  }

  Future<void> setCrashReporting(bool value) async {
    final previous = CrashLog.reportEnabled;
    CrashLog.reportEnabled = value;
    try {
      await diagnostics.write(value);
    } catch (_) {
      CrashLog.reportEnabled = previous;
      rethrow;
    }
  }

  String exportFileName() {
    final current = runtime.policy;
    final day = current.attributionDay(current.now).replaceAll('-', '');
    return 'zhixin-$day.zhixin.zip';
  }

  Future<void> resetAllData() async {
    final handler = onResetAllData;
    if (handler != null) {
      await handler();
    }
  }
}

/// 每日截止小时与时间口径的唯一持有者。
///
/// 保存截止小时与撤销该提交之后都调用 [refresh] 从设置仓库重读；读到新值时换掉
/// 缓存并通知一次应用根推进数据代次，页面与共用服务下一次读取就拿到新口径。
/// 页面只读 [policy]，不再各自缓存截止小时。
class TimePolicyController {
  TimePolicyController({
    required this.settings,
    required this.clock,
    required this.onChanged,
  });

  final SettingsRepository settings;
  final Clock clock;

  /// 截止小时变化后的通知动作；应用根在这里推进数据代次，让页面重读一次。
  final void Function() onChanged;

  int _cutoffHour = defaultDayCutoffHour;

  /// 当前截止小时；启动时与保存、撤销之后都经 [refresh] 更新。
  int get cutoffHour => _cutoffHour;

  /// 当前时间口径；每次读取按最新截止小时构造，服务不缓存旧口径。
  TimePolicy get policy => TimePolicy(clock: clock, cutoffHour: _cutoffHour);

  /// 从设置仓库重读截止小时；没有变化时不通知。
  Future<void> refresh() async {
    final hour = requireDayCutoffHour(
      await settings.cutoffHour() ?? defaultDayCutoffHour,
    );
    if (hour == _cutoffHour) return;
    _cutoffHour = hour;
    onChanged();
  }
}

import '../ai/ai_chat_service.dart';
import '../ai/llm_config.dart';
import '../ai/llm_config_store.dart';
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
import 'time_policy_controller.dart';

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

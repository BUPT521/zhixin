import 'package:flutter/foundation.dart' show kReleaseMode;

import 'app_composition.dart';
import 'application/prefetch_results.dart';
import 'application/prefetch_service.dart';
import 'data/diagnostics/crash_log.dart';
import 'platform/diagnostics_store.dart';

/// 二级界面首屏的预读策略：一级界面切进来之后，在后台读一次它下面几个二级
/// 界面的首屏（ADR-0029）。
///
/// 只读首屏一份结果，不保持订阅：页面打开之后照常订阅数据层的更新，写入、
/// 撤销与换库之后仍由数据层推送重读（ADR-0014）。启动时不把四个栏目的二级
/// 页面一起读：首屏只承担首页与其余三栏本身，用不到的内容不占启动时间与内存。
class AppPrefetchPolicy {
  AppPrefetchPolicy(this._composition);

  final AppComposition _composition;

  /// 预读入口；页面打开时先看有没有已经读完的结果。
  late final PrefetchService prefetch = PrefetchService(
    clock: _composition.clock,
    tasks: {
      // 首页没有二级入口：记忆、设置与数据版本都从“我的”进入，切到“我的”时一并预读。
      PrefetchArea.records: [_warmRecordsSearchOptions],
      PrefetchArea.plan: [_warmPlanSearchOptions],
      PrefetchArea.mine: [
        _warmMemoryPage,
        _warmDataVersionPage,
        _warmSettingsPage,
        _warmCloudBackups,
        _warmPluginSettings,
      ],
    },
  );

  /// 记忆页一屏：从“我的”进入记忆时直接有内容。
  Future<void> _warmMemoryPage() async {
    await prefetch.warm<MemoryPagePrewarm>(
      PrefetchKey.memory,
      () => _composition.services.memory.edit.watchMemories().first,
    );
  }

  /// 数据版本页一屏：读历史、撤销判断、存储占用与恢复点，通常是这几页里最慢的一页。
  Future<void> _warmDataVersionPage() async {
    await prefetch.warm<DataVersionPrewarm>(
      PrefetchKey.dataVersion,
      () => _composition.services.data.versions.watchOverview().first,
    );
  }

  /// 记录查找的范围选项：目标与材料，查找页打开时不再等这两项。
  Future<void> _warmRecordsSearchOptions() async {
    await prefetch.warm<RecordsSearchOptionsPrewarm>(
      PrefetchKey.recordsSearchOptions,
      () async {
        final (goals, materials) = await (
          _composition.services.study.plan.activeGoals(),
          _composition.services.library.material.list(),
        ).wait;
        return (goals: goals, materials: materials);
      },
    );
  }

  /// 安排查找的目标选项。
  Future<void> _warmPlanSearchOptions() async {
    await prefetch.warm<PlanSearchGoalsPrewarm>(
      PrefetchKey.planSearchGoals,
      _composition.services.study.plan.goals,
    );
  }

  /// 设置页本机读取的一组结果：诊断与匿名统计两个开关。
  Future<void> _warmSettingsPage() async {
    await prefetch.warm<SettingsPagePrewarm>(PrefetchKey.settings, () async {
      final reportCrashes = await DiagnosticsStore(
        _composition.devicePaths.filesDir,
      ).read(fallback: !kReleaseMode);
      CrashLog.reportEnabled = reportCrashes;
      final reportUsage = await _composition.services.account.activeReport
          .enabled();
      return (reportCrashes: reportCrashes, reportUsage: reportUsage);
    });
  }

  /// 云端备份列表：只有登录之后才有，未登录时这一项不读。
  Future<void> _warmCloudBackups() async {
    final services = _composition.services;
    if (!(await services.account.account.snapshot()).signedIn) return;
    await prefetch.warm<CloudBackupsPrewarm>(
      PrefetchKey.cloudBackups,
      services.account.backups.list,
    );
  }

  /// 人格与插件页读的 `app_meta`：运行时提前加载一次，两页打开时不再摆骨架。
  Future<void> _warmPluginSettings() async {
    await prefetch.warm<PluginSettingsPrewarm>(
      PrefetchKey.pluginSettings,
      () async {
        await _composition.services.plugins.runtime.load();
        return true;
      },
    );
  }
}

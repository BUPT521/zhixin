import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'ai/ai_chat_service.dart';
import 'app_composition.dart';
import 'app_services.dart';
import 'app_space_coordinator.dart';
import 'application/context_service.dart' show maxContextEvidenceHits;
import 'application/service_runtime.dart';
import 'application/update_check_service.dart';
import 'data/cloud/device_preferences_store.dart';
import 'data/cloud/server_client.dart' show ServerClient;
import 'data/db/database_gate.dart';
import 'data/db/guarded_database.dart';
import 'data/diagnostics/crash_log.dart';
import 'data/repository/action_receipt_repository.dart';
import 'data/repository/attempt_repository.dart';
import 'data/repository/conversation_repository.dart';
import 'data/repository/material_repository.dart';
import 'data/repository/memory_repository.dart';
import 'data/repository/question_repository.dart';
import 'data/repository/task_repository.dart';
import 'domain/models/source_excerpt.dart';
import 'domain/rules/time_policy.dart';
import 'domain/models/model_usage.dart';
import 'platform/app_paths.dart';
import 'platform/first_frame.dart';
import 'startup_failure_page.dart';
import 'ui/design/theme.dart';
import 'ui/design/theme_preference_controller.dart';
import 'ui/shared/workspace_widgets.dart';

/// 打开一次库，把仓库与服务挂在这里；页面不从各自开库。
class AppScope extends StatefulWidget {
  const AppScope({
    super.key,
    required this.child,
    this.crashLog,
    this.ai,
    this.clock,
    this.serverClientFactory,
    this.spaces,
    this.spaceId = AppSpaces.local,
    this.changeSpace,
    required this.themeMode,
    required this.themeAccent,
    this.networkAllowed,
    this.onAgreeTerms,
    this.updates,
    this.waitForData = true,
    this.afterSpaceSwitch = false,
    this.onAccountNotice,
    this.confirmSpend,
    this.onTakeAccountNotice,
  });

  final Widget child;
  final CrashLog? crashLog;
  final AppSpaces? spaces;
  final String spaceId;
  final Future<void> Function(
    String id, {
    required bool adoptLocal,
    required bool deleteCurrent,
    String? label,
  })?
  changeSpace;
  final ServerClient Function(String baseUrl)? serverClientFactory;
  final BuddyAi? ai;
  final ThemePreferenceController<ThemeMode> themeMode;
  final ThemePreferenceController<ZhixinAccent> themeAccent;
  final ValueListenable<bool>? networkAllowed;
  final Future<void> Function()? onAgreeTerms;
  final UpdateCheckService? updates;
  final bool waitForData;

  /// 这一份作用域是登录、退出或删号之后换空间新开的：首轮同步不等启动延迟，
  /// 开库完成就排一期，用户不必在空的首页上再等一档才看到拉回来的记录
  /// （ADR-0164）。
  final bool afterSpaceSwitch;

  final void Function(String notice)? onAccountNotice;
  final ConfirmSpend? confirmSpend;
  final String Function()? onTakeAccountNotice;
  final Clock? clock;

  static AppScopeState of(BuildContext context) {
    final data = context.dependOnInheritedWidgetOfExactType<_AppScopeData>();
    assert(data != null, 'AppScope 不在树上');
    return data!.state;
  }

  static AppScopeState? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AppScopeData>()?.state;

  @override
  State<AppScope> createState() => AppScopeState();
}

class AppScopeState extends State<AppScope> {
  final ValueNotifier<int> dataVersion = ValueNotifier<int>(0);
  final BroughtSources broughtSources = BroughtSources();

  late final AppComposition _composition = AppComposition(
    clock: widget.clock ?? systemClock,
    dataVersion: dataVersion,
    networkAllowedSource: () => networkAllowed,
    spaces: widget.spaces,
    spaceId: widget.spaceId,
    changeSpace: widget.changeSpace,
    crashLogOverride: widget.crashLog,
    serverClientFactory: widget.serverClientFactory,
    ai: widget.ai,
    updates: widget.updates,
    onAccountNotice: widget.onAccountNotice,
    confirmSpend: widget.confirmSpend,
    syncFirstRoundImmediately: widget.afterSpaceSwitch,
  );

  late final AppSpaceCoordinator _spaces = _composition.spaceCoordinator;

  AppPaths get paths => _composition.paths;
  AppPaths get devicePaths => widget.spaces?.device ?? paths;
  String get spaceId => widget.spaceId;
  AppSpaces? get spaces => widget.spaces;
  bool get managesSpaces => widget.changeSpace != null;
  bool get networkAllowed => widget.networkAllowed?.value ?? true;
  bool get dataReady => _initDone && _initError == null;

  CrashLog get crashLog => _composition.crashLog;
  Clock get clock => _composition.clock;
  TimePolicy get timePolicy => _composition.timePolicy;

  AppServices? _servicesOverride;

  /// 页面经这里取到的服务集合；测试可用 [AppScopeTesting.replaceServices]
  /// 换成替身，生产运行始终是装配出来的那一份。
  AppServices get services => _servicesOverride ?? _composition.services;
  ChatServices get chat => services.chat;
  StudyServices get study => services.study;
  LibraryServices get library => services.library;
  MemoryServices get memory => services.memory;
  SettingsServices get settings => services.settings;
  DataServices get data => services.data;
  AccountServices get accountServices => services.account;

  /// 进入功能入口时记一个当天功能位；实际记录与发送由上报服务按同意状态、
  /// 统计开关与白名单处理，页面只传固定编号（ADR-0138、ADR-0139）。
  void recordTelemetryFeature(String feature) {
    unawaited(accountServices.activeReport.recordFeature(feature));
  }

  Future<String> serverBaseUrl() async {
    final spaces = widget.spaces;
    if (spaces != null) {
      return DevicePreferencesStore(filesDir: spaces.device.filesDir)
          .serverBaseUrl();
    }
    return _composition.serverBaseUrl();
  }

  String takeAccountNotice() => widget.onTakeAccountNotice?.call() ?? '';
  ThemePreferenceController<ThemeMode> get themeMode => widget.themeMode;
  ThemePreferenceController<ZhixinAccent> get themeAccent => widget.themeAccent;

  Future<void> agreeToTerms() async {
    final agree = widget.onAgreeTerms;
    if (agree != null) await agree();
  }

  void resumeAfterConsent({bool reportActive = true}) =>
      _composition.resumeAfterConsent(reportActive: reportActive);

  Future<void> configureServerBaseUrl(String address) =>
      _composition.configureServerBaseUrl(address);

  Future<void> clearAllData({required String password}) =>
      _spaces.clearAllData(password: password);

  Future<void> deleteLocalSpace(String id) => _spaces.deleteLocalSpace(id);

  /// 切换空间时旧页面可能仍在树中，关闭一开始就停止交付旧数据。
  bool isCurrentData(int version) =>
      mounted && !_spaces.closing && dataVersion.value == version;

  Future<void> closeSpace() => _spaces.closeSpace();
  Future<bool> modelReady() => _composition.modelReady();

  Object? _startupFailure;
  StackTrace? _startupStack;
  bool _retryingStartup = false;
  late Future<void> ready;
  bool _initDone = false;
  Object? _initError;
  StackTrace? _initStack;

  Future<void> _initTracked() async {
    _initDone = false;
    _initError = null;
    _initStack = null;
    final previousFailure = _startupFailure;
    final previousStack = _startupStack;
    try {
      await _composition.initialize(
        previousFailure: previousFailure,
        previousStack: previousStack,
      );
      _startupFailure = null;
      _startupStack = null;
    } catch (error, stack) {
      try {
        _composition.crashLogOrNull?.record(
          error,
          stack,
          kind: 'database_open',
        );
      } catch (_) {}
      _startupFailure = error;
      _startupStack = stack;
      _initError = error;
      _initStack = stack;
      _initDone = true;
      rethrow;
    }
    _initDone = true;
  }

  Future<void> _retryStartup() async {
    if (_retryingStartup) return;
    setState(() => _retryingStartup = true);
    await _composition.discardPartialInitialization();
    final next = _initTracked();
    setState(() {
      ready = next;
    });
    try {
      await next;
    } catch (_) {
    } finally {
      if (mounted) setState(() => _retryingStartup = false);
    }
  }

  @visibleForTesting
  late final AppScopeTesting testing = AppScopeTesting._(this);

  @override
  void initState() {
    super.initState();
    // 替换资料库后同一个编号可能对应另一条记录，查找页选中的来源随旧库失效。
    dataVersion.addListener(broughtSources.clear);
    ready = _initTracked();
    unawaited(
      ready
          .then<void>((_) {}, onError: (Object error, StackTrace stack) {})
          .whenComplete(FirstFrameGate.release),
    );
  }

  @override
  void dispose() {
    dataVersion.removeListener(broughtSources.clear);
    broughtSources.dispose();
    _composition.dispose();
    dataVersion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final allowed = widget.networkAllowed;
    if (allowed == null) return _content(allowNetwork: true);
    return ValueListenableBuilder<bool>(
      valueListenable: allowed,
      builder: (context, value, _) => _content(allowNetwork: value),
    );
  }

  Widget _content({required bool allowNetwork}) {
    final child = NetworkAllowedScope(
      allowed: allowNetwork,
      child: widget.child,
    );
    // 初始化进行中被关闭时，旧页面保持启动页占位，直到应用根换上新空间：
    // 已经打开过的装配仍按原页面显示，由切换遮罩挡住操作与返回。
    if (_composition.closing && !_composition.initialized) {
      return const forui.FScaffold(childPad: false, child: StartupSplash());
    }
    if (!widget.waitForData) {
      return _AppScopeData(state: this, child: child);
    }
    if (_initDone) {
      if (_initError case final error?) {
        return _failure(error, _initStack, allowNetwork: allowNetwork);
      }
      return _AppScopeData(state: this, child: child);
    }
    return FutureBuilder<void>(
      future: ready,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _failure(
            snapshot.error!,
            snapshot.stackTrace,
            allowNetwork: allowNetwork,
          );
        }
        if (snapshot.connectionState == ConnectionState.done) {
          return _AppScopeData(state: this, child: child);
        }
        return const forui.FScaffold(childPad: false, child: StartupSplash());
      },
    );
  }

  Widget _failure(
    Object error,
    StackTrace? stack, {
    required bool allowNetwork,
  }) => StartupFailurePage(
    error: error,
    stack: stack,
    retrying: _retryingStartup,
    onRetry: _retryStartup,
    diagnostics: startupDiagnostics(error, stack),
    networkAllowed: allowNetwork,
  );
}

class _AppScopeData extends InheritedWidget {
  const _AppScopeData({required this.state, required super.child});

  final AppScopeState state;

  @override
  bool updateShouldNotify(_AppScopeData oldWidget) => oldWidget.state != state;
}

class NetworkAllowedScope extends InheritedWidget {
  const NetworkAllowedScope({
    super.key,
    required this.allowed,
    required super.child,
  });

  final bool allowed;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<NetworkAllowedScope>()
          ?.allowed ??
      true;

  @override
  bool updateShouldNotify(NetworkAllowedScope oldWidget) =>
      oldWidget.allowed != allowed;
}

@visibleForTesting
final class AppScopeTesting {
  const AppScopeTesting._(this._state);

  final AppScopeState _state;

  GuardedDatabase get db => _state._composition.db;
  DatabaseGate get gate => _state._composition.gate;
  ServiceRuntime get runtime => _state._composition.runtime;

  ConversationRepository get conversations => _state._composition.conversations;
  QuestionRepository get questions => _state._composition.questions;
  AttemptRepository get attempts => _state._composition.attempts;
  TaskRepository get tasks => _state._composition.tasks;
  MemoryRepository get memories => _state._composition.memories;
  MaterialRepository get materials => _state._composition.materials;
  ActionReceiptRepository get receipts => _state._composition.receipts;

  /// 用替身替换本次测试经 [AppScopeState] 取到的服务集合。
  ///
  /// 只改页面看到的服务，不改装配出来的数据库与后台任务；测试可以用它把
  /// 材料或查找服务换成会失败的替身，生产服务本身不再保留故障注入字段。
  void replaceServices(AppServices services) {
    _state._servicesOverride = services;
  }

  /// 取消尚未触发的语义索引安静期刷新，避免写入之后的后台补齐改变测试
  /// 刻意构造的空索引状态。
  void cancelIndexRefresh() {
    _state._composition.maintenance.cancelIndexTimer();
  }
}

/// 用户从查找结果带入本次回答的来源；只对下一次回答有效。
///
/// 来源按 01 §1“对象引用”的写法记录，形如 `attempt/<uuid>`、`message/<uuid>`、
/// `material_page/<页主键>`（材料页标识用由材料编号与页码推出的页主键，其余
/// 记录用 UUIDv7 文本主键，ADR-0018）。发送讨论或请求提示、讲解时取走本轮的选择。
/// 选择本身不写入数据库，用户在回答期间另选的来源留给下一次求助。
class BroughtSources extends ChangeNotifier {
  static final _identity = RegExp(
    r'^(material_page/[0-9a-z-]+|message/[0-9a-z-]+|question/[0-9a-z-]+'
    r'|attempt/[0-9a-z-]+)$',
  );

  final SelectedSources _selection = {};
  int _revision = 0;

  Set<String> get identities => Set.unmodifiable(_selection.keys);
  SelectedSources get selection => Map.unmodifiable(_selection);
  bool get isEmpty => _selection.isEmpty;
  int get length => _selection.length;

  /// 认得来源标识时才加入；重复加入不增加条数。
  bool add(String identity, {SourceExcerpt? excerpt}) {
    final value = identity.trim();
    if (!_identity.hasMatch(value)) return false;
    if (_selection.containsKey(value)) {
      // 从同一条记录重新选择另一处时，以最后一次选择为准。
      if (excerpt == null) return false;
    } else if (length >= maxContextEvidenceHits) {
      return false;
    }
    _selection[value] = excerpt;
    _revision++;
    notifyListeners();
    return true;
  }

  void remove(String identity) {
    _revision++;
    if (!_selection.containsKey(identity)) return;
    _selection.remove(identity);
    notifyListeners();
  }

  void clear() {
    _revision++;
    if (isEmpty) return;
    _selection.clear();
    notifyListeners();
  }

  /// 用户主动清除和发送前取走选择都能撤销。换库、重新选择或开始下一问后，
  /// 旧操作不再有权恢复原来的来源。整份文件由讨论页随这次选择一起恢复。
  ({SelectedSources sources, bool Function() undo}) clearWithUndo() {
    final selected = selection;
    clear();
    final revision = _revision;
    return (
      sources: selected,
      undo: () {
        if (_revision != revision || _selection.isNotEmpty) return false;
        _revision++;
        if (selected.isNotEmpty) {
          _selection.addAll(selected);
          notifyListeners();
        }
        return true;
      },
    );
  }

  /// 在第一次异步操作前领取，避免另一条并行提问重复使用同一份授权。
  /// 仅在消息或草稿未能保存时尝试恢复。
  ({
    Set<String> identities,
    SelectedSources sources,
    void Function() restoreIfUnsent,
  })
  beginSend() {
    final taken = clearWithUndo();
    return (
      identities: Set.unmodifiable(taken.sources.keys),
      sources: taken.sources,
      restoreIfUnsent: taken.undo,
    );
  }
}

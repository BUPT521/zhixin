import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'ai/ai_chat_service.dart';
import 'app_composition.dart';
import 'app_services.dart';
import 'app_space_coordinator.dart';
import 'application/brought_sources.dart';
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
import 'data/repository/knowledge_tag_repository.dart';
import 'data/repository/material_repository.dart';
import 'data/repository/memory_repository.dart';
import 'data/repository/question_repository.dart';
import 'data/repository/study_log_repository.dart';
import 'data/repository/task_repository.dart';
import 'domain/rules/time_policy.dart';
import 'platform/app_paths.dart';
import 'platform/first_frame.dart';
import 'startup_failure_page.dart';
import 'ui/theme.dart';
import 'ui/theme_preference_controller.dart';
import 'ui/workspace_widgets.dart';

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
    this.onAccountNotice,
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
  final void Function(String notice)? onAccountNotice;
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

  AppServices get services => _composition.services;
  ChatServices get chat => _composition.services.chat;
  StudyServices get study => _composition.services.study;
  LibraryServices get library => _composition.services.library;
  MemoryServices get memory => _composition.services.memory;
  SettingsServices get settings => _composition.services.settings;
  DataServices get data => _composition.services.data;
  AccountServices get accountServices => _composition.services.account;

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
    ready = _initTracked();
    unawaited(
      ready
          .then<void>((_) {}, onError: (Object error, StackTrace stack) {})
          .whenComplete(FirstFrameGate.release),
    );
  }

  @override
  void dispose() {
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
  KnowledgeTagRepository get tags => _state._composition.tags;
  AttemptRepository get attempts => _state._composition.attempts;
  TaskRepository get tasks => _state._composition.tasks;
  MemoryRepository get memories => _state._composition.memories;
  MaterialRepository get materials => _state._composition.materials;
  StudyLogRepository get studyLogs => _state._composition.studyLogs;
  ActionReceiptRepository get receipts => _state._composition.receipts;

  @visibleForTesting
  void failNextMaterialPagesRead() {
    _state.library.material.nextPagesFailure = StateError('测试注入：材料页码读取失败');
  }

  @visibleForTesting
  void failNextMaterialSearch() {
    _state.library.search.nextMaterialSearchFailure = StateError('测试注入：材料查找失败');
  }
}

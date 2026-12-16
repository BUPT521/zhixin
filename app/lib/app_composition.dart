import 'dart:async';
import 'dart:io' show Directory;

import 'package:flutter/foundation.dart' show ValueNotifier, kReleaseMode;

import 'ai/ai_chat_service.dart';
import 'domain/models/buddy_protocol.dart';
import 'ai/llm_config.dart';
import 'ai/llm_config_store.dart';
import 'app_maintenance.dart';
import 'app_services.dart';
import 'app_space_coordinator.dart';
import 'application/account_service.dart';
import 'application/active_report_service.dart';
import 'application/cloud_backup_service.dart';
import 'application/context_service.dart';
import 'application/continue_service.dart';
import 'application/cross_session_service.dart';
import 'application/discussion_service.dart';
import 'application/embedding_settings.dart';
import 'application/evidence_service.dart';
import 'application/feedback_service.dart';
import 'application/learning_service.dart';
import 'application/material_service.dart';
import 'application/memory_scope_service.dart';
import 'application/memory_service.dart';
import 'application/plan_service.dart';
import 'application/search_index_service.dart';
import 'application/search_service.dart';
import 'application/service_runtime.dart';
import 'application/settings_persona_store.dart';
import 'application/settings_service.dart';
import 'application/study_log_service.dart';
import 'application/sync_service.dart';
import 'application/time_policy_controller.dart';
import 'application/undo_service.dart';
import 'application/update_check_service.dart';
import 'data/asset_store.dart';
import 'data/attachment_store.dart';
import 'data/backup/data_package_service.dart';
import 'data/cloud/account_store.dart';
import 'data/cloud/device_preferences_store.dart';
import 'data/cloud/server_client.dart';
import 'data/cloud/sync_preferences_store.dart';
import 'data/cloud/telemetry_store.dart';
import 'data/db/app_database.dart';
import 'data/db/database_gate.dart';
import 'data/db/guarded_database.dart';
import 'data/db/local_data_reset.dart';
import 'data/db/raw_executor.dart';
import 'data/db/root_zone.dart';
import 'data/db/write_transactions.dart';
import 'data/diagnostics/crash_log.dart';
import 'data/repository/action_receipt_repository.dart';
import 'data/repository/attempt_repository.dart';
import 'data/repository/conversation_repository.dart';
import 'data/repository/evidence_repository.dart';
import 'data/repository/knowledge_tag_repository.dart';
import 'data/repository/material_repository.dart';
import 'data/repository/memory_repository.dart';
import 'data/repository/question_repository.dart';
import 'data/repository/settings_repository.dart';
import 'data/repository/study_log_repository.dart';
import 'data/repository/task_repository.dart';
import 'data/vector/embedding_config_store.dart';
import 'domain/models/restore_inspection.dart';
import 'domain/rules/schema_version.dart';
import 'domain/rules/time_policy.dart';
import 'platform/app_info.dart';
import 'platform/app_paths.dart';
import 'platform/diagnostics_store.dart';
import 'platform/release_signing_key.dart';
import 'platform/secure_secret_store.dart';
import 'plugins/persona/persona_catalog.dart';

/// 应用根装配：打开一次库，把仓库、服务与运行环境按依赖顺序建好。
class AppComposition {
  AppComposition({
    required this.clock,
    required this.dataVersion,
    required this.networkAllowedSource,
    this.spaces,
    this.spaceId = AppSpaces.local,
    this.changeSpace,
    this.crashLogOverride,
    this.serverClientFactory,
    this.ai,
    this.updates,
    this.onAccountNotice,
  });

  final Clock clock;
  final ValueNotifier<int> dataVersion;
  final AppSpaces? spaces;
  final String spaceId;
  final Future<void> Function(
    String id, {
    required bool adoptLocal,
    required bool deleteCurrent,
    String? label,
  })?
  changeSpace;
  final CrashLog? crashLogOverride;
  final void Function(String notice)? onAccountNotice;
  final ServerClient Function(String baseUrl)? serverClientFactory;
  final BuddyAi? ai;
  final UpdateCheckService? updates;
  final bool Function() networkAllowedSource;

  bool get networkAllowed => networkAllowedSource();
  late final AppSpaceCoordinator spaceCoordinator = AppSpaceCoordinator(this);
  late final AppMaintenance maintenance = AppMaintenance(this);
  bool get managesSpaces => changeSpace != null;

  late AppPaths paths;
  AppPaths get devicePaths => spaces?.device ?? paths;
  CrashLog? _crashLog;
  CrashLog get crashLog => _crashLog ?? crashLogOverride!;
  CrashLog? get crashLogOrNull => _crashLog ?? crashLogOverride;

  bool get initialized => _initialized;
  bool _initialized = false;

  RawDatabase? _connection;
  late final GuardedDatabase _db = GuardedDatabase(
    gate: _gate,
    resolve: () => _connection!,
  );
  bool _dbWired = false;
  GuardedDatabase get db => _db;
  final DatabaseGate _gate = DatabaseGate();
  DatabaseGate get gate => _gate;

  int _operationEpoch = 0;
  int get operationEpoch => _operationEpoch;

  late ConversationRepository _conversations;
  late QuestionRepository _questions;
  late KnowledgeTagRepository _tags;
  late AttemptRepository _attempts;
  late TaskRepository _tasks;
  late MemoryRepository _memories;
  late MaterialRepository _materials;
  late StudyLogRepository _studyLogs;
  late ActionReceiptRepository _receipts;

  late LlmConfigStore _llmStore;
  late final SecretStore _modelSettings = managesSpaces
      ? SpaceModelSettings(paths)
      : SecureSecretStore();
  AiChatService? _configuredAi;

  AccountService? _accountService;
  ActiveReportService? _activeReportService;
  FeedbackService? _feedbackService;
  UpdateCheckService? _updateCheckService;
  late DevicePreferencesStore _devicePreferences;
  late SyncPreferencesStore _syncPreferences;
  CloudBackupService? _cloudBackups;
  SyncService? _cloudSync;

  AccountService get account => _accountService!;
  DevicePreferencesStore get devicePreferences => _devicePreferences;
  Future<String> serverBaseUrl() => _devicePreferences.serverBaseUrl();
  SyncService? get sync => _cloudSync;
  ActiveReportService? get activeReport => _activeReportService;

  BuddyAi get _ai => ai ?? _configuredAi!;

  late DataPackageService _dataPackages;
  late AssetStore _assets;
  late AttachmentCache _attachmentCache;
  late PersonaCatalog _personas;

  DataPackageService get dataPackages => _dataPackages;
  AssetStore get assets => _assets;
  AttachmentCache get attachmentCache => _attachmentCache;
  PersonaCatalog get personas => _personas;

  late final TimePolicyController _timePolicy = TimePolicyController(
    settings: _settings,
    clock: clock,
    onChanged: _onTimePolicyChanged,
  );

  TimePolicy get timePolicy => _timePolicy.policy;

  late final ServiceRuntime _runtime = ServiceRuntime(
    policySource: () => timePolicy,
    filesDirSource: () => paths.filesDir,
    dataEpochSource: () => _operationEpoch,
    live: _db.live,
    recordFailure: crashLog.record,
  );

  ServiceRuntime get runtime => _runtime;

  ConversationRepository get conversations => _conversations;
  QuestionRepository get questions => _questions;
  KnowledgeTagRepository get tags => _tags;
  AttemptRepository get attempts => _attempts;
  TaskRepository get tasks => _tasks;
  MemoryRepository get memories => _memories;
  MaterialRepository get materials => _materials;
  StudyLogRepository get studyLogs => _studyLogs;
  ActionReceiptRepository get receipts => _receipts;

  late final EvidenceRepository _evidenceRepository = EvidenceRepository(_db);
  late final EmbeddingConfigStore _embeddingStore = EmbeddingConfigStore(
    _modelSettings,
  );

  late final EmbeddingSettingsService _embeddingSettings =
      EmbeddingSettingsService(
        store: _embeddingStore,
        index: _searchIndex,
        serverEndpoint: () => account.embeddingEndpoint(),
      );

  SearchIndexService? _searchIndexService;
  SearchIndexService? get currentSearchIndex => _searchIndexService;

  static const Set<String> searchIndexSourceTables = {
    'material_page',
    'question',
    'message',
    'attempt',
  };

  SearchIndexService get _searchIndex =>
      _searchIndexService ??= SearchIndexService(
        repository: _evidenceRepository,
        indexPath: paths.vectorIndexPath,
        indexLogPath: paths.vectorLogPath,
        epoch: () async => '${zhixinSchemaVersion}_$_operationEpoch',
        clock: clock,
        recordFailure: crashLog.record,
        cacheWrites: () async {
          if (!networkAllowed) return false;
          final snapshot = await account.snapshot();
          return snapshot.signedIn && snapshot.autoSync;
        },
        shareSignature: _embeddingShareSignature,
        networkAllowed: networkAllowedSource,
      );

  String _embeddingShareSignature() {
    final config = _embeddingSettings.current;
    if (config == null) return 'off';
    final materials = [...config.materialIds]..sort();
    return '${config.shareScope.value}|${materials.join(',')}';
  }

  late final CrossSessionService _crossSession = CrossSessionService(
    repository: _evidenceRepository,
  );

  late final EvidenceService _evidence = EvidenceService(
    repository: _evidenceRepository,
    index: _searchIndex,
    crossSession: _crossSession,
  );

  late final AppServices _services = AppServices(
    chat: ChatServices(
      discussion: _discussion,
      learning: _learning,
      context: _context,
    ),
    study: StudyServices(
      plan: _plan,
      studyLogs: _studyLogService,
      continueLast: _continueLast,
    ),
    library: LibraryServices(
      material: _material,
      search: _search,
      searchIndexFactory: () => _searchIndex,
    ),
    memory: MemoryServices(edit: _memoryEdit),
    settings: SettingsServices(
      edit: _settingsEdit,
      embedding: _embeddingSettings,
      personas: _personas,
      aiFactory: () => _ai,
    ),
    data: DataServices(
      packages: _dataPackages,
      receipts: _receipts,
      undo: _undo,
      restorePackage: restorePackage,
    ),
    account: AccountServices(
      account: account,
      backups: _cloudBackups!,
      sync: _cloudSync!,
      activeReport: _activeReportService!,
      updates: _updateCheckService!,
      feedback: _feedbackService!,
    ),
  );

  AppServices get services => _services;

  late final _transactions = WriteTransactions(_db, clock: clock);
  late final _settings = SettingsRepository(_db);

  late final ContextService _context = ContextService(
    tasks: _tasks,
    attempts: _attempts,
    questions: _questions,
    tags: _tags,
    studyLogs: _studyLogs,
    memories: _memories,
    conversations: _conversations,
    materials: _materials,
    runtime: _runtime,
    evidence: _evidence,
    personaSource: () async {
      final text = await _personas.loadActiveText();
      if (text == null) return null;
      final active = _personas.active;
      return active == null
          ? null
          : BuddyPersona(name: active.name, text: text);
    },
  );

  late final MaterialService _material = MaterialService(
    materials: _materials,
    transactions: _transactions,
    runtime: _runtime,
    receipts: _receipts,
    account: account,
    assets: _assets,
  );

  late final SearchService _search = SearchService(
    evidence: _evidence,
    materials: _materials,
  );

  late final ContinueService _continueLast = ContinueService(
    conversations: _conversations,
    activity: _context.loadActivity,
    runtime: _runtime,
  );

  late final MemoryScopeService _memoryScope = MemoryScopeService(
    conversations: _conversations,
  );

  late final DiscussionService _discussion = DiscussionService(
    conversations: _conversations,
    questions: _questions,
    attempts: _attempts,
    ai: _ai,
    context: _context,
    memoryScope: _memoryScope,
    memories: _memories,
    receipts: _receipts,
    tasks: _tasks,
    materials: _materials,
    runtime: _runtime,
    transactions: _transactions,
    cleanupAttachmentPaths: _cleanupAttachmentPaths,
    assets: _assets,
    cache: _attachmentCache,
  );

  late final LearningService _learning = LearningService(
    assets: _assets,
    cache: _attachmentCache,
    questions: _questions,
    attempts: _attempts,
    conversations: _conversations,
    tags: _tags,
    memories: _memories,
    receipts: _receipts,
    tasks: _tasks,
    ai: _ai,
    context: _context,
    runtime: _runtime,
    transactions: _transactions,
  );

  late final PlanService _plan = PlanService(
    tasks: _tasks,
    runtime: _runtime,
    transactions: _transactions,
    receipts: _receipts,
  );

  late final StudyLogService _studyLogService = StudyLogService(
    studyLogs: _studyLogs,
    settings: _settings,
    transactions: _transactions,
    runtime: _runtime,
    receipts: _receipts,
  );

  late final MemoryService _memoryEdit = MemoryService(
    _memories,
    tasks: _tasks,
    materials: _materials,
    transactions: _transactions,
    runtime: _runtime,
    receipts: _receipts,
  );

  late final SettingsService _settingsEdit = SettingsService(
    settings: _settings,
    transactions: _transactions,
    llmStore: _llmStore,
    ai: _configuredAi!,
    runtime: _runtime,
    timePolicy: _timePolicy,
    packages: _dataPackages,
    diagnostics: DiagnosticsStore(devicePaths.filesDir),
    crashReportingDefault: !kReleaseMode,
    authorizeConfig: (config) => account.prepareModelConfig(config),
    onResetAllData: resetAllData,
  );

  late final UndoService _undo = UndoService(
    receipts: _receipts,
    transactions: _transactions,
    clock: clock,
  );

  Future<void> _cleanupAttachmentPaths(Iterable<String> paths) => _gate.shared(
    () => AttachmentStore(
      filesDir: this.paths.filesDir,
      isProtected: _attachmentCache.protects,
    ).cleanupCandidates(_db, paths),
  );

  Future<void> initialize({
    Object? previousFailure,
    StackTrace? previousStack,
  }) async {
    paths = spaces?.pathsFor(spaceId) ?? await AppPaths.resolve();
    await paths.ensureDirectories();
    _crashLog = crashLogOverride ?? CrashLog(filesDir: devicePaths.filesDir);
    crashLog.recordLaunch();
    if (previousFailure != null) {
      crashLog.record(previousFailure, previousStack, kind: 'startup_previous');
    }
    _db.onCommitted = maintenance.onCommitted;
    _db.onCommitError = (error, stack) =>
        crashLog.record(error, stack, kind: 'post_commit');
    _dbWired = true;
    try {
      _llmStore = LlmConfigStore(_modelSettings);
      _devicePreferences = DevicePreferencesStore(
        filesDir: devicePaths.filesDir,
      );
      _syncPreferences = SyncPreferencesStore(filesDir: paths.filesDir);
      _accountService = AccountService(
        store: AccountStore(SecureSecretStore()),
        devicePreferences: _devicePreferences,
        syncPreferences: _syncPreferences,
        deviceName: '知新 ${appVersion.split('+').first}',
        clientFactory: serverClientFactory,
        networkAllowed: networkAllowedSource,
        onSyncStateCleared: managesSpaces
            ? null
            : () => _cloudSync?.releaseSyncCursor() ?? Future<void>.value(),
        acceptsSession: managesSpaces
            ? (session) =>
                  syncScopeFor(session.userId, session.serverOrigin) == spaceId
            : null,
        onSignedIn: managesSpaces
            ? (session, profile) async {
                onAccountNotice?.call(
                  'signed_in:${profile?.displayLabel ?? ''}',
                );
                await spaceCoordinator.changeSpace(
                  syncScopeFor(session.userId, session.serverOrigin),
                  adoptLocal: spaceId == AppSpaces.local,
                  label: profile == null || profile.displayLabel.isEmpty
                      ? null
                      : '${profile.displayLabel} · ${Uri.parse(session.serverOrigin).authority}',
                );
              }
            : null,
        onSignedOut: managesSpaces
            ? (deleteSpace) async {
                onAccountNotice?.call('');
                await spaceCoordinator.changeSpace(
                  AppSpaces.local,
                  deleteCurrent: deleteSpace,
                );
              }
            : null,
        onSessionExpired: managesSpaces
            ? () {
                unawaited(() async {
                  try {
                    onAccountNotice?.call('session_expired');
                    await spaceCoordinator.changeSpace(AppSpaces.local);
                  } catch (error, stack) {
                    crashLog.record(
                      error,
                      stack,
                      kind: 'account_space_expired',
                    );
                  }
                }());
              }
            : null,
      );
      await _accountService!.serverOrigin();
      _activeReportService = ActiveReportService(
        store: TelemetryStore(filesDir: devicePaths.filesDir),
        signedIn: () async => (await account.snapshot()).session != null,
        serverBaseUrl: account.serverBaseUrl,
        crashLog: crashLog,
        appVersion: appVersion,
        clientFactory: account.createClient,
        networkAllowed: networkAllowedSource,
      );
      _feedbackService = FeedbackService(
        serverBaseUrl: account.serverBaseUrl,
        clientFactory: serverClientFactory == null
            ? null
            : account.createClient,
      );
      _updateCheckService =
          updates ??
          UpdateCheckService(
            serverBaseUrl: account.serverBaseUrl,
            appVersion: appVersion,
            publicKeyPem: releasePublicKeyPem,
            recordFailure: (error, stack, {required kind}) =>
                crashLog.record(error, stack, kind: kind, report: false),
          );
      _configuredAi = AiChatService(
        store: _llmStore,
        configSource: _configuredModelConfig,
      );
      _assets = AssetStore(filesDir: paths.filesDir, clock: clock);
      _attachmentCache = AttachmentCache(filesDir: () => paths.filesDir);
      _dataPackages = DataPackageService(
        filesDir: paths.filesDir,
        dbPath: paths.dbPath,
        appVersion: appVersion,
        schemaVersion: zhixinSchemaVersion,
        clock: clock,
      );
      await _dataPackages.recoverInterruptedRestore();
      await _open();
      _personas = PersonaCatalog(store: SettingsPersonaStore(_settings, clock));
      await _personas.ensureInitialized();
      _cloudBackups = CloudBackupService(
        account: account,
        packages: _dataPackages,
        filesDir: paths.filesDir,
        clock: clock,
      );
      _cloudSync = SyncService(
        account: account,
        database: _db,
        assets: _assets,
        cache: _attachmentCache,
        clock: clock,
        recordFailure: (error, stack, {required kind}) =>
            crashLog.record(error, stack, kind: kind),
        networkAllowed: networkAllowedSource,
      );
      final embeddingConfig = await _embeddingSettings.read();
      _embeddingSettings.apply(embeddingConfig);
      if (_embeddingSettings.configured ||
          Directory(_searchIndex.documentIndexDirectory).existsSync()) {
        maintenance.refreshSearchIndexNow();
      }
      maintenance.scheduleAttachmentMaintenance();
      if (networkAllowed) unawaited(_cloudSync!.schedule());
      maintenance.scheduleActiveReport();
      _initialized = true;
    } catch (_) {
      await discardPartialInitialization();
      rethrow;
    }
  }

  /// 用户补同意须知后恢复待同步队列、按期匿名上报与语义索引补算。
  void resumeAfterConsent({bool reportActive = true}) {
    if (!networkAllowed || !_initialized || closing) return;
    unawaited(
      _cloudSync?.schedule(delay: const Duration(seconds: 1)) ??
          Future<void>.value(),
    );
    if (reportActive) {
      unawaited(_activeReportService?.reportIfDue() ?? Future<void>.value());
    }
    if (_embeddingSettings.configured) {
      maintenance.refreshSearchIndexNow();
    }
  }

  /// 用整库 `.zhixin.zip` 预检包覆盖当前本机空间，并在恢复后重新加载人格与索引。
  Future<void> restorePackage(RestoreInspection inspection) async {
    maintenance.cancelIndexTimer();
    await _searchIndexService?.release();
    await _gate.exclusive(() async {
      await _dataPackages.restorePackage(
        inspection,
        currentDb: _connection!,
        openDb: _open,
      );
      await _attachmentCache.markPendingRebuild();
      _operationEpoch++;
      _searchIndexService?.invalidatePending();
    });
    await _personas.load();
    await _invalidatePendingWork();
    maintenance.scheduleAttachmentMaintenance();
    if (networkAllowed) {
      unawaited(_cloudSync?.schedule() ?? Future<void>.value());
    }
  }

  /// 清空当前本机学习数据并重建空库。
  Future<void> resetAllData() async {
    maintenance.cancelIndexTimer();
    await _searchIndexService?.release();
    await _gate.exclusive(() async {
      await _resetStudyData();
      _operationEpoch++;
      _searchIndexService?.invalidatePending();
    });
    await _personas.ensureInitialized();
    await _invalidatePendingWork();
  }

  /// 释放启动失败那一次半途建好的服务与连接，重试时重新初始化，但不永久关闭门或维护器。
  Future<void> discardPartialInitialization() async {
    _operationEpoch++;
    _initialized = false;
    maintenance.cancelIndexTimer();
    _accountService?.dispose();
    _accountService = null;
    _activeReportService = null;
    _feedbackService = null;
    _updateCheckService = null;
    _cloudBackups = null;
    _configuredAi?.dispose();
    _configuredAi = null;
    await (_cloudSync?.close() ?? Future<void>.value());
    _cloudSync = null;
    final index = _searchIndexService;
    _searchIndexService = null;
    if (index != null) await index.close();
    final previous = _connection;
    _connection = null;
    if (previous != null) {
      try {
        await previous.close();
      } catch (_) {}
    }
  }

  Future<void> discardConnection() => discardPartialInitialization();

  Future<RawDatabase> _open() async {
    final connection = await openZhixinDatabase(
      path: paths.dbPath,
      clock: clock,
    );
    _connection = connection;
    _db.connectionReplaced();
    await _bind();
    return connection;
  }

  Future<void> _bind() async {
    final connection = _db;
    await _timePolicy.refresh();
    _conversations = ConversationRepository(connection, clock: clock);
    _tags = KnowledgeTagRepository(connection, clock: clock);
    _questions = QuestionRepository(connection, tags: _tags, clock: clock);
    _attempts = AttemptRepository(connection, clock: clock);
    _tasks = TaskRepository(connection, clock: clock);
    _memories = MemoryRepository(connection, clock: clock);
    _materials = MaterialRepository(connection, clock: clock, assets: _assets);
    _studyLogs = StudyLogRepository(connection, clock: clock);
    _receipts = ActionReceiptRepository(connection, clock: clock);
  }

  void _onTimePolicyChanged() {
    dataVersion.value++;
  }

  Future<void> _invalidatePendingWork() async {
    _operationEpoch++;
    dataVersion.value++;
    _db.notifyAllTables();
    maintenance.cancelIndexTimer();
    maintenance.refreshSearchIndexNow();
  }

  Future<void> _resetStudyData() async {
    await _connection?.close();
    _connection = null;
    await _searchIndexService?.release();
    await deleteLocalStudyData(
      filesDir: paths.filesDir,
      dbPath: paths.dbPath,
      vectorIndexPath: paths.vectorIndexPath,
    );
    await paths.ensureDirectories();
    await _open();
  }

  Future<LlmConfig?> _configuredModelConfig() async {
    final read = await _llmStore.read();
    final stored = read.valueOrNull;
    if (read.failureOrNull case final failure?) {
      throw LlmConfigReadFailure(failure.detail ?? failure.message);
    }
    return account.authorizeModelConfig(stored ?? const LlmConfig());
  }

  Future<bool> modelReady() async => (await account.snapshot()).signedIn;

  Future<void> configureServerBaseUrl(String address) =>
      account.configureServerBaseUrl(
        address,
        schemaVersion: zhixinSyncProtocolVersion,
        backupSchemaVersion: zhixinSchemaVersion,
      );

  Future<void>? _closing;
  bool get closing => _closing != null;

  Future<void> close() => _closing ??= runWithRealAsync(_closeNow);

  Future<void> _closeNow() async {
    _operationEpoch++;
    maintenance.dispose();
    if (_dbWired) {
      _db.stopLiveQueries();
      _gate.stopAccepting();
    }
    _accountService?.dispose();
    _configuredAi?.dispose();
    await (_cloudSync?.close() ?? Future<void>.value());
    final index = _searchIndexService;
    _searchIndexService = null;
    if (index != null) await index.close();
    if (_connection != null) {
      await _db.close(permanent: true);
      _connection = null;
    } else if (_dbWired) {
      await _db.closeGate();
    }
  }

  void dispose() => unawaited(close());
}

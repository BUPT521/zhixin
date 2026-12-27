import 'dart:async';
import 'dart:io' show Directory;

import 'package:flutter/foundation.dart' show ValueNotifier;

import 'ai/ai_chat_service.dart';
import 'domain/models/buddy_protocol.dart';
import 'domain/models/model_usage.dart';
import 'ai/llm_config.dart';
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
import 'application/image_ocr_service.dart';
import 'application/material_service.dart';
import 'application/memory_service.dart';
import 'application/persona_catalog.dart';
import 'application/plan_service.dart';
import 'application/search_index_service.dart';
import 'application/search_service.dart';
import 'application/service_runtime.dart';
import 'application/settings_service.dart';
import 'application/sync_service.dart';
import 'application/trash_service.dart';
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
import 'data/repository/sync_repository.dart';
import 'data/db/database_gate.dart';
import 'data/db/drift/tables.dart' show syncedTableNames;
import 'data/db/guarded_database.dart';
import 'data/db/local_data_reset.dart';
import 'data/db/raw_executor.dart';
import 'data/db/root_zone.dart';
import 'data/db/write_transactions.dart';
import 'data/diagnostics/crash_log.dart';
import 'data/repository/action_receipt_repository.dart';
import 'data/repository/attempt_repository.dart';
import 'data/repository/continue_queries.dart';
import 'data/repository/conversation_repository.dart';
import 'data/repository/evidence_repository.dart';
import 'data/repository/material_repository.dart';
import 'data/repository/memory_repository.dart';
import 'data/repository/question_repository.dart';
import 'data/repository/settings_repository.dart';
import 'data/repository/task_repository.dart';
import 'data/vector/embedding_config_store.dart';
import 'domain/models/restore_inspection.dart';
import 'domain/rules/embedding.dart';
import 'domain/rules/schema_version.dart';
import 'domain/rules/time_policy.dart';
import 'platform/app_info.dart';
import 'platform/app_paths.dart';
import 'platform/release_signing_key.dart';
import 'platform/secure_secret_store.dart';
import 'platform/transfer_runtime.dart';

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
    this.confirmSpend,
    this.databaseOpener,
    this.syncFirstRoundImmediately = false,
    this.attachmentMaintenanceInterval =
        AppMaintenance.defaultMaintenanceInterval,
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
  final ConfirmSpend? confirmSpend;
  final ServerClient Function(String baseUrl)? serverClientFactory;
  final BuddyAi? ai;
  final UpdateCheckService? updates;
  final bool Function() networkAllowedSource;

  /// 装配好之后的第一轮自动同步是否立刻排期。
  ///
  /// 冷启动按 [SyncService.schedule] 的默认延迟排队，先让首屏与开库跑完；登录、
  /// 退出与删号之后换空间新开的装配没有首屏要等，立即排一期，用户不必在空的
  /// 首页上等下一档才看到拉回来的记录（ADR-0164）。
  final bool syncFirstRoundImmediately;

  /// 启动之后补跑附件与回执回收的间隔；测试用较短的间隔核对周期执行。
  final Duration attachmentMaintenanceInterval;

  /// 测试替换的开库入口，用来暂停初始化或注入失败；生产使用 [openZhixinDatabase]。
  final Future<RawDatabase> Function(String path, Clock clock)? databaseOpener;

  bool get networkAllowed => networkAllowedSource();
  late final AppSpaceCoordinator spaceCoordinator = AppSpaceCoordinator(this);
  late final AppMaintenance maintenance = AppMaintenance(
    this,
    maintenanceInterval: attachmentMaintenanceInterval,
  );
  bool get managesSpaces => changeSpace != null;

  late AppPaths paths;
  AppPaths get devicePaths => spaces?.device ?? paths;
  CrashLog? _crashLog;
  CrashLog get crashLog => _crashLog ?? crashLogOverride!;
  CrashLog? get crashLogOrNull => _crashLog ?? crashLogOverride;

  bool get initialized => _initialized;
  bool _initialized = false;

  /// 正在进行的初始化；关闭时先等它按 [closing] 收尾，避免旧装配在关库后
  /// 继续打开连接或启动维护。
  Future<void>? _initializing;
  bool _closeRequested = false;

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

  /// 已提交的本机业务行修改计数，接收云端期间据此判断旧库在拉取期间是否被改过。
  int _localDataChanges = 0;
  int get localDataChanges => _localDataChanges;

  /// 九个仓库只建一份并绑定持有动态连接的 [_db]：恢复、清空等换库之后继续
  /// 读写当前库，时间戳与附件目录沿用装配时的 [clock] 与 [_assets]，重开连接
  /// 时不重建仓库。
  late final ConversationRepository _conversations = ConversationRepository(
    _db,
    clock: clock,
  );
  late final QuestionRepository _questions = QuestionRepository(
    _db,
    clock: clock,
  );
  late final AttemptRepository _attempts = AttemptRepository(_db, clock: clock);
  late final TaskRepository _tasks = TaskRepository(_db, clock: clock);
  late final MemoryRepository _memories = MemoryRepository(_db, clock: clock);
  late final MaterialRepository _materials = MaterialRepository(
    _db,
    clock: clock,
    assets: _assets,
  );
  late final ActionReceiptRepository _receipts = ActionReceiptRepository(
    _db,
    clock: clock,
  );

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

  late final TimePolicy timePolicy = TimePolicy(clock: clock);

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
  AttemptRepository get attempts => _attempts;
  TaskRepository get tasks => _tasks;
  MemoryRepository get memories => _memories;
  MaterialRepository get materials => _materials;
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
        confirmSpend: confirmSpend,
        lookupTask: account.taskReceipt,
      );

  SearchIndexService? _searchIndexService;
  SearchIndexService? get currentSearchIndex => _searchIndexService;

  static const Set<String> searchIndexSourceTables = {
    'material_page',
    'question',
    'message',
    'attempt',
  };

  /// 来源的父记录；它们变化会连带改变子来源是否仍有效，更新前要换成子来源。
  static const Set<String> searchIndexParentTables = {
    'material',
    'conversation',
  };

  /// 提交回调里的表与行标识到索引来源定位；解析有缺口时调用方退回全量刷新。
  Future<({List<SemanticLocator> locators, bool unresolved})>
  semanticLocatorsForIndexRows(Map<String, Set<String>> rows) =>
      _evidenceRepository.semanticLocatorsForRows(rows);

  SearchIndexService get _searchIndex =>
      _searchIndexService ??= SearchIndexService(
        repository: _evidenceRepository,
        indexPath: paths.vectorIndexPath,
        indexLogPath: paths.vectorLogPath,
        epoch: () async => '${zhixinSchemaVersion}_$_operationEpoch',
        clock: clock,
        recordFailure: crashLog.record,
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
    study: StudyServices(plan: _plan, continueLast: _continueLast),
    library: LibraryServices(
      imageOcr: _imageOcr,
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
      sync: _cloudSync!,
      receipts: _receipts,
      undo: _undo,
      trash: _trash,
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
    memories: _memories,
    conversations: _conversations,
    materials: _materials,
    runtime: _runtime,
    evidence: _evidence,
    personaSource: () async {
      final active = await _personas.readActive();
      return active == null
          ? null
          : BuddyPersona(name: active.name, text: active.text);
    },
  );

  late final ImageOcrService _imageOcr = ImageOcrService(
    account: account,
    runtime: _runtime,
    allowImages: () async {
      final read = await _llmStore.read();
      return read.failureOrNull == null &&
          (read.valueOrNull?.allowImages ?? true);
    },
  );

  late final MaterialService _material = MaterialService(
    materials: _materials,
    transactions: _transactions,
    runtime: _runtime,
    receipts: _receipts,
    account: account,
    assets: _assets,
    confirmSpend: confirmSpend,
  );

  late final SearchService _search = SearchService(
    evidence: _evidence,
    materials: _materials,
  );

  late final ContinueService _continueLast = ContinueService(
    conversations: _conversations,
    queries: ContinueQueries(_db),
    activity: _context.loadActivity,
    upcoming: () =>
        _context.loadActivity(dueWithin: ContinueService.deskHorizon),
    runtime: _runtime,
  );

  late final DiscussionService _discussion = DiscussionService(
    conversations: _conversations,
    questions: _questions,
    attempts: _attempts,
    ai: _ai,
    context: _context,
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

  late final MemoryService _memoryEdit = MemoryService(
    _memories,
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
    packages: _dataPackages,
    authorizeConfig: (config) => account.prepareModelConfig(config),
    onResetAllData: resetAllData,
  );

  late final UndoService _undo = UndoService(
    receipts: _receipts,
    transactions: _transactions,
    clock: clock,
    databaseEpoch: () => _operationEpoch,
  );

  late final TrashService _trash = TrashService(
    _db,
    _transactions,
    _receipts,
    _assets,
    () async => (await account.snapshot()).signedIn,
    clock: clock,
    tasks: _tasks,
    materials: _materials,
    questions: _questions,
    memories: _memories,
    conversations: _conversations,
  );

  TrashService get trash => _trash;

  Future<void> _cleanupAttachmentPaths(Iterable<String> paths) => _gate.shared(
    () => AttachmentStore(
      filesDir: this.paths.filesDir,
      isProtected: _attachmentCache.protects,
      clock: clock,
    ).cleanupCandidates(_db, paths),
  );

  Future<void> initialize({
    Object? previousFailure,
    StackTrace? previousStack,
  }) async {
    final future = _initialize(
      previousFailure: previousFailure,
      previousStack: previousStack,
    );
    _initializing = future;
    try {
      await future;
    } finally {
      if (identical(_initializing, future)) _initializing = null;
    }
  }

  Future<void> _initialize({
    Object? previousFailure,
    StackTrace? previousStack,
  }) async {
    if (closing) return;
    paths = spaces?.pathsFor(spaceId) ?? await AppPaths.resolve();
    await paths.ensureDirectories();
    if (closing) return;
    _crashLog = crashLogOverride ?? CrashLog(filesDir: devicePaths.filesDir);
    crashLog.recordLaunch();
    if (previousFailure != null) {
      crashLog.record(previousFailure, previousStack, kind: 'startup_previous');
    }
    _db.onCommittedWithRows = (tables, rows) {
      if (tables.any(syncedTableNames.contains)) _localDataChanges++;
      maintenance.onCommitted(tables, rows);
    };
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
            ? (session) => session.spaceId == spaceId
            : null,
        onSignedIn: managesSpaces
            ? (session, profile, {required restoring}) async {
                // 登录成功不另外提示；清掉还没显示的“登录已失效”。
                onAccountNotice?.call('');
                await spaceCoordinator.changeSpace(
                  session.spaceId,
                  adoptLocal: !restoring && spaceId == AppSpaces.local,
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
      if (closing) return;
      _activeReportService = ActiveReportService(
        store: TelemetryStore(filesDir: devicePaths.filesDir),
        signedIn: () async => (await account.snapshot()).session != null,
        serverBaseUrl: account.serverBaseUrl,
        crashLog: crashLog,
        appVersion: appVersion,
        platform: telemetryPlatformName,
        clientFactory: account.createClient,
        networkAllowed: networkAllowedSource,
      );
      _feedbackService = FeedbackService(
        serverBaseUrl: account.serverBaseUrl,
        clientFactory: serverClientFactory == null
            ? null
            : account.createClient,
        networkAllowed: networkAllowedSource,
      );
      _updateCheckService =
          updates ??
          UpdateCheckService(
            serverBaseUrl: account.serverBaseUrl,
            appVersion: appVersion,
            releaseTrustJson: releaseTrustJson,
            recordFailure: (error, stack, {required kind}) =>
                crashLog.record(error, stack, kind: kind),
            networkAllowed: networkAllowedSource,
          );
      _configuredAi = AiChatService(
        store: _llmStore,
        configSource: _configuredModelConfig,
        recognizeImage: _imageOcr.attachment,
        confirmSpend: confirmSpend,
        lookupTask: account.taskReceipt,
      );
      _assets = AssetStore(filesDir: paths.filesDir, clock: clock);
      _attachmentCache = AttachmentCache(
        filesDir: () => paths.filesDir,
        clock: clock,
      );
      _dataPackages = DataPackageService(
        filesDir: paths.filesDir,
        dbPath: paths.dbPath,
        appVersion: appVersion,
        schemaVersion: zhixinSchemaVersion,
        clock: clock,
      );
      await _dataPackages.recoverInterruptedRestore();
      if (closing) return;
      await _open();
      if (closing) return;
      _personas = PersonaCatalog(
        store: SettingsPersonaStore(_settings, _transactions),
      );
      await _personas.load();
      if (closing) return;
      _cloudBackups = CloudBackupService(
        transferActivity: TransferRuntime.setActive,
        account: account,
        packages: _dataPackages,
        filesDir: paths.filesDir,
        clock: clock,
      );
      _cloudSync = SyncService(
        isUnmetered: TransferRuntime.isUnmetered,
        receiveCloud: _receiveCloud,
        account: account,
        database: _db,
        assets: _assets,
        cache: _attachmentCache,
        clock: clock,
        recordFailure: (error, stack, {required kind}) =>
            crashLog.record(error, stack, kind: kind),
        networkAllowed: networkAllowedSource,
        databaseEpoch: () => _operationEpoch,
      );
      final transferOwner = Object();
      _cloudSync!.progressEvents.listen(
        (progress) => TransferRuntime.setActive(
          transferOwner,
          progress?.phase == SyncPhase.uploading ||
              progress?.phase == SyncPhase.downloading,
        ),
        onDone: () => TransferRuntime.setActive(transferOwner, false),
      );
      final embeddingConfig = await _embeddingSettings.read();
      if (closing) return;
      _embeddingSettings.apply(embeddingConfig);
      if (_embeddingSettings.configured ||
          Directory(_searchIndex.documentIndexDirectory).existsSync()) {
        maintenance.refreshSearchIndexNow();
      }
      maintenance.scheduleAttachmentMaintenance();
      if (networkAllowed) {
        unawaited(
          _cloudSync!.schedule(
            delay: syncFirstRoundImmediately
                ? Duration.zero
                : SyncService.defaultScheduleDelay,
          ),
        );
      }
      maintenance.scheduleActiveReport();
      if (closing) return;
      _initialized = true;
    } catch (_) {
      if (closing) return;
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

  Future<SyncResult?> _receiveCloud(
    RebaselineConfirmation confirmation,
    Future<bool> Function(String packagePath) saveBackup,
  ) async {
    final sync = _cloudSync!;
    void check() {
      if (_closeRequested ||
          !networkAllowed ||
          sync.account.identityEpoch != confirmation.epoch) {
        throw const SyncIdentityChanged();
      }
      if (confirmation.databaseEpoch != _operationEpoch) {
        throw const SyncDatabaseReplaced();
      }
    }

    return sync.withSyncPaused(() async {
      check();
      // 第一段停写不停读：导出与保存备份期间界面仍可读取旧库。备份基于
      // 这一段的同一个一致视图，之后拉取放在锁外，主库继续可读可写。
      ({int changes})? prepared;
      final backupTemp = await Directory.systemTemp.createTemp(
        'zhixin_receive_backup_',
      );
      try {
        final backupPath = '${backupTemp.path}/before-sync.zhixin.zip';
        prepared = await _gate.writeBarrier<({int changes})?>(() async {
          check();
          await _dataPackages.exportPackageTo(backupPath);
          final verification = await _dataPackages.inspectPackageFile(
            backupPath,
          );
          await verification.dispose();
          check();
          if (!await saveBackup(backupPath)) return null;
          check();
          return (changes: _localDataChanges);
        });
      } finally {
        try {
          await backupTemp.delete(recursive: true);
        } catch (_) {
          // 临时备份删不掉不影响本次接收；残留文件由系统清理。
        }
      }
      if (prepared == null) return null;
      check();

      // 第二段：候选库拉取只写临时目录，不占用主库的读写队列。
      SyncResult? result;
      final temp = await Directory.systemTemp.createTemp('zhixin-sync-');
      try {
        final path = '${temp.path}/$zhixinDbFileName';
        final staged = await openZhixinDatabase(path: path, clock: clock);
        final receiver = SyncService(
          isUnmetered: TransferRuntime.isUnmetered,
          account: sync.account,
          database: staged,
          pullOnly: true,
          progressTarget: sync,
          assets: AssetStore(filesDir: temp.path, clock: clock),
          cache: AttachmentCache(filesDir: () => temp.path, clock: clock),
          clock: clock,
          networkAllowed: () {
            check();
            return true;
          },
          databaseEpoch: () => _operationEpoch,
          recordFailure: sync.recordFailure,
        );
        try {
          var pulled = await receiver.syncNow();
          while (true) {
            final cursor = await receiver.repo.cursor();
            if (cursor.generation != confirmation.state.generation ||
                cursor.lastSeq < confirmation.state.head) {
              throw const SyncGenerationChanged();
            }
            final packages = DataPackageService(
              filesDir: temp.path,
              dbPath: path,
              appVersion: appVersion,
              schemaVersion: zhixinSchemaVersion,
              clock: clock,
            );
            RestoreInspection? inspection;
            try {
              final candidatePath = '${temp.path}/candidate.zhixin.zip';
              await packages.exportPackageTo(
                candidatePath,
                includeReadingPage: false,
              );
              final ready = await packages.inspectPackageFile(candidatePath);
              inspection = ready;
              check();
              final latest = await sync.prepareRebaseline();
              check();
              if (latest.state.generation != cursor.generation ||
                  latest.state.head < cursor.lastSeq) {
                throw const SyncGenerationChanged();
              }
              if (latest.state.head > cursor.lastSeq) {
                final more = await receiver.syncNow();
                pulled = SyncResult(
                  pulledCommits: pulled.pulledCommits + more.pulledCommits,
                  downloadedAssets:
                      pulled.downloadedAssets + more.downloadedAssets,
                );
                continue;
              }
              // 第三段独占换库：拉取期间允许用户写入，换库前复核旧库的
              // 业务行没有被改过，改过就放弃这次接收并保留本机修改。
              await _gate.exclusive<void>(() async {
                check();
                if (_localDataChanges != prepared!.changes) {
                  throw StateError('接收期间本机数据有修改，这次没有替换本机数据；请核对后重新接收云端记录');
                }
                maintenance.cancelIndexTimer();
                _searchIndexService?.invalidatePending();
                await _searchIndexService?.release();
                check();
                await _dataPackages.restorePackage(
                  ready,
                  currentDb: _connection!,
                  openDb: _open,
                  acceptCloud: (db) async {
                    check();
                    await SyncRepository(
                      db,
                      clock: clock,
                    ).acceptCloud(cursor.lastSeq, cursor.generation);
                    check();
                  },
                );
                _operationEpoch++;
                await _attachmentCache.markPendingRebuild();
              });
              result = pulled;
              break;
            } finally {
              await inspection?.dispose();
            }
          }
        } finally {
          await receiver.close();
          await staged.close();
        }
      } finally {
        try {
          await temp.delete(recursive: true);
        } catch (_) {
          // 临时目录清理失败不影响已经完成的接收；残留文件由系统清理。
        }
      }
      await sync.releaseSyncCursor();
      await _personas.load();
      await _invalidatePendingWork();
      maintenance.scheduleAttachmentMaintenance();
      return result;
    });
  }

  /// 用整库 `.zhixin.zip` 预检包覆盖当前本机空间，并在恢复后重新加载人格与索引。
  Future<void> restorePackage(RestoreInspection inspection) async {
    maintenance.cancelIndexTimer();
    await _whileSyncPausedForReplace(
      () => _gate.exclusive(() async {
        // 释放索引也放在独占区内：换库期间不再打开或写入旧路径的向量存储，
        // 释放返回后目录才可以被恢复流程替换。
        _searchIndexService?.invalidatePending();
        await _searchIndexService?.release();
        await _dataPackages.restorePackage(
          inspection,
          currentDb: _connection!,
          openDb: _open,
        );
        _operationEpoch++;
        _searchIndexService?.invalidatePending();
        await _attachmentCache.markPendingRebuild();
      }),
    );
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
    await _whileSyncPausedForReplace(
      () => _gate.exclusive(() async {
        _searchIndexService?.invalidatePending();
        await _searchIndexService?.release();
        await _resetStudyData();
        _operationEpoch++;
        _searchIndexService?.invalidatePending();
      }),
    );
    await _personas.load();
    await _invalidatePendingWork();
  }

  /// 整库替换（恢复、清空）期间暂停同步：先等在途一轮结束，期间不再接受新一轮，
  /// 替换之后旧代次的写入按 [SyncDatabaseReplaced] 作废，不再写进新库。
  ///
  /// 与接收云端（[receiveCloud]）同一口径；暂停在取得独占锁之前进入，避免在途
  /// 一轮的写入排在换库之后拿到新连接。
  Future<T> _whileSyncPausedForReplace<T>(Future<T> Function() action) {
    final sync = _cloudSync;
    if (sync == null) return action();
    return sync.withSyncPaused(() async {
      // 暂停之后再出现一轮，说明有路径绕过了排期；宁可放弃这次替换。
      if (sync.syncing) throw const SyncDatabaseReplaced();
      return action();
    });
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
    final opener = databaseOpener;
    final connection = await (opener != null
        ? opener(paths.dbPath, clock)
        : openZhixinDatabase(path: paths.dbPath, clock: clock));
    _connection = connection;
    _db.connectionReplaced();
    return connection;
  }

  Future<void> _invalidatePendingWork() async {
    if (_closeRequested) return;
    _operationEpoch++;
    dataVersion.value++;
    _db.notifyAllTables();
    maintenance.cancelIndexTimer();
    maintenance.refreshSearchIndexNow();
  }

  Future<void> _resetStudyData() async {
    await _connection?.close();
    _connection = null;
    try {
      await deleteLocalStudyData(
        filesDir: paths.filesDir,
        dbPath: paths.dbPath,
        vectorIndexPath: paths.vectorIndexPath,
      );
    } finally {
      // 删除可能只完成一部分：无论成败都重建空库，连接不能停在空；失败说明由
      // deleteLocalStudyData 抛出，重新打开之后再交给界面。
      await paths.ensureDirectories();
      await _open();
    }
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
      account.configureServerBaseUrl(address);

  Future<void>? _closing;
  bool get closing => _closeRequested;

  Future<void> close() {
    final existing = _closing;
    if (existing != null) return existing;
    _closeRequested = true;
    return _closing = runWithRealAsync(_closeNow);
  }

  Future<void> _closeNow() async {
    final initializing = _initializing;
    if (initializing != null) {
      try {
        await initializing;
      } catch (_) {
        // 初始化失败或按关闭请求收尾的结果都交给下面的清理步骤处理。
      }
    }
    _operationEpoch++;
    final attachmentsDone = maintenance.dispose();
    if (_dbWired) {
      _db.stopLiveQueries();
      _gate.stopAccepting();
    }
    _accountService?.dispose();
    _configuredAi?.dispose();
    await (_cloudSync?.close() ?? Future<void>.value());
    final index = _searchIndexService;
    _searchIndexService = null;
    await attachmentsDone;
    try {
      if (index != null) await index.close();
    } finally {
      if (_connection != null) {
        await _db.close(permanent: true);
        _connection = null;
      } else if (_dbWired) {
        await _db.closeGate();
      }
    }
  }

  void dispose() => unawaited(close());
}

/// 以同步表 `setting` 为后端的人格配置存储：应用装配时把设置仓接入人格清单接口。
///
/// 一个自定义人格一行（`persona.item.<标识>`），`persona.active` 一行，写入走
/// 应用统一的写事务并登记 `sync_outbox`，换设备之后照常同步（清单 B15）。
final class SettingsPersonaStore implements PersonaStore {
  const SettingsPersonaStore(this._settings, this._transactions);

  final SettingsRepository _settings;
  final WriteTransactions _transactions;

  @override
  Future<Map<String, Object?>?> read(String key) => _settings.settingValue(key);

  @override
  Future<Map<String, Map<String, Object?>?>> readAll(String prefix) =>
      _settings.settingValues(prefix);

  @override
  Future<void> merge(String key, Map<String, Object?> value) async {
    await _transactions.run((txn) async {
      final existing = await _settings.settingValue(key, transaction: txn);
      await _settings.setSetting(key, {...?existing, ...value}, txn);
      return txn.result();
    });
  }

  @override
  Future<void> delete(String key) async {
    await _transactions.run((txn) async {
      await _settings.deleteSetting(key, txn);
      return txn.result();
    });
  }
}

import 'dart:async';
import 'dart:io' show File;

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'ai/ai_chat_service.dart';
import 'app_scope.dart';
import 'application/update_check_service.dart';
import 'data/cloud/server_client.dart' show ServerClient;
import 'domain/rules/time_policy.dart';
import 'domain/models/model_usage.dart';
import 'ui/design/zhixin_dialog.dart';
import 'ui/shared/quota_text.dart';
import 'data/diagnostics/crash_log.dart';
import 'platform/app_paths.dart';
import 'platform/first_frame.dart';
import 'platform/landscape_system_bars.dart';
import 'platform/onboarding_store.dart';
import 'platform/theme_preference_store.dart';
import 'ui/features/home_shell.dart';
import 'ui/features/onboarding_consent.dart';
import 'ui/features/onboarding_controller.dart';
import 'ui/features/onboarding_page.dart';
import 'ui/shared/space_switch_guard.dart';
import 'ui/design/narrow_window_guard.dart';
import 'ui/design/scroll_behavior.dart';
import 'ui/design/theme.dart';
import 'ui/design/theme_preference_controller.dart';
import 'ui/design/zhixin_toast.dart';

class ZhixinApp extends StatefulWidget {
  const ZhixinApp({
    super.key,
    this.crashLog,
    this.ai,
    this.themeMode,
    this.themeAccent,
    this.clock,
    this.spaces,
    this.spaceId = AppSpaces.local,
    this.serverClientFactory,
    this.onboardingStore,
    this.onboardingRecord,
    this.signedIn = false,
    this.reportingEnabled = false,
    this.updates,
  });

  /// 启动时先建好的崩溃记录；测试或路径解析失败时为空。
  final CrashLog? crashLog;

  /// 回答来源；测试可以换成固定回答，为空时读取设置里的模型配置。
  final BuddyAi? ai;

  /// 启动前读到的外观；为空时跟随系统，测试与路径解析失败走这里。
  final ThemePreferenceController<ThemeMode>? themeMode;

  /// 启动前读到的主题色；为空时用默认的蓝色。
  final ThemePreferenceController<ZhixinAccent>? themeAccent;

  /// 时间来源；为空时取系统时钟，测试传固定时钟。
  final Clock? clock;
  final AppSpaces? spaces;
  final String spaceId;
  final ServerClient Function(String baseUrl)? serverClientFactory;

  /// 设备级引导状态；为空表示这条装配不经过首次启动引导（测试）。
  final OnboardingStore? onboardingStore;

  /// 启动时读到的引导状态；为空按全新安装处理。
  final OnboardingRecord? onboardingRecord;

  /// 启动时是否已经登录；中途退出引导之后据此直接到外观这一步。
  final bool signedIn;

  /// 匿名使用统计与崩溃与诊断上报共用的当前开关；同意对话框按它显示，默认关闭
  /// （ADR-0154 决定 4）。
  final bool reportingEnabled;

  /// 更新检查服务；测试注入计数用的替身，为空时按当前服务地址新建。
  final UpdateCheckService? updates;

  @override
  State<ZhixinApp> createState() => _ZhixinAppState();
}

class _ZhixinAppState extends State<ZhixinApp> with WidgetsBindingObserver {
  late ThemePreferenceController<ThemeMode> _themeMode =
      widget.themeMode ?? ThemePreferenceController.mode();
  late ThemePreferenceController<ZhixinAccent> _themeAccent =
      widget.themeAccent ?? ThemePreferenceController.accent();
  late String _spaceId = widget.spaceId;
  GlobalKey<AppScopeState> _scopeKey = GlobalKey<AppScopeState>();
  GlobalKey<NavigatorState> _navigator = GlobalKey<NavigatorState>();
  bool _askingSpend = false;
  var _changingSpace = false;

  Future<bool> _confirmSpend(
    GlobalKey<AppScopeState> owner,
    SpendRequest request,
  ) async {
    if (!mounted || owner != _scopeKey) return false;
    final context = _navigator.currentState?.overlay?.context;
    final account = owner.currentState?.accountServices.account;
    if (context == null ||
        _changingSpace ||
        !_networkAllowed.value ||
        account == null ||
        _askingSpend) {
      return false;
    }
    final epoch = account.identityEpoch;
    _askingSpend = true;
    try {
      String balance = '';
      if (request.needPaid) {
        try {
          final quota = await account.quota().timeout(
            const Duration(seconds: 5),
          );
          final free = quota.freeRemaining;
          final paid = quota.remainingPoints;
          balance = [
            if (quota.freePoints <= 0)
              '免费额度不限。'
            else if (free != null)
              '免费剩余 ${pointAmount(free)} 分。',
            if (paid != null) '购买积分余额 ${pointAmount(paid)} 分。',
          ].join();
        } catch (_) {
          balance = '暂时无法读取余额。';
        }
        if (!context.mounted ||
            !mounted ||
            owner != _scopeKey ||
            account.disposed ||
            account.identityEpoch != epoch ||
            !_networkAllowed.value ||
            _changingSpace) {
          return false;
        }
      }
      final answer = await confirmZhixin(
        context: context,
        title: request.needPaid ? '使用购买积分？' : '确认解析范围',
        content: Text(
          request.needPaid
              ? '${usagePurposeLabel(request.purpose)}预计共用 ${pointAmount(request.estimate)} 分，含免费额度。本次最多使用 ${request.ceiling} 分，免费额度不足的部分从购买积分扣除。$balance可在账号页调整消费授权。'
              : '第 ${request.pageFrom}–${request.pageTo} 页中，已有 ${request.reusedPages} 页可复用，需新解析 ${request.newPages} 页。预计最高 ${pointAmount(request.estimate)} 分，只对新识别成功的页面计费。',
        ),
        confirmLabel: request.needPaid ? '仅本次允许' : '确认解析',
      );
      return answer &&
          mounted &&
          owner == _scopeKey &&
          !account.disposed &&
          account.identityEpoch == epoch &&
          _networkAllowed.value &&
          !_changingSpace;
    } finally {
      _askingSpend = false;
    }
  }

  /// 当前这一份作用域是不是换空间之后新开的。
  ///
  /// 登录、退出与删号都会换到一个新的空间并按新的 key 重开一次，新作用域的首轮
  /// 同步立即排期；冷启动保持启动同步原有的延迟（ADR-0164）。
  var _afterSpaceSwitch = false;

  Object? _spaceSwitchError;
  String? _spaceSwitchTargetId;
  var _spaceSwitchAdoptLocal = false;
  String? _spaceSwitchLabel;

  /// 首次启动引导的状态；为空时直接显示首页。
  OnboardingController? _onboarding;

  /// 引导状态写在设备级位置，设置页的同意入口也要写它。
  OnboardingStore? _onboardingStore;

  /// 联网开关：同意用户须知之后才打开，匿名上报与启动时的更新检查都看它。
  late final ValueNotifier<bool> _networkAllowed;

  /// 换空间之后要在新首页上说的一句；会话过期经过这里。
  ///
  /// 换空间会连导航栈一起重建，提示不能靠旧页面的上下文显示，因此先放在应用
  /// 根部，新的首页挂上之后读走一次。
  String? _pendingAccountNotice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _onboardingStore = widget.onboardingStore;
    final store = _onboardingStore;
    if (store == null) {
      // 没有引导装配时不写设备级同意状态，但静态值可能被上一个测试改过；
      // 按默认允许处理，避免同进程内的用例互相影响。
      CrashLog.consentAllowed = true;
      _networkAllowed = ValueNotifier(true);
      return;
    }
    final record = widget.onboardingRecord ?? const OnboardingRecord();
    final entry = OnboardingController.entryFor(record);
    _networkAllowed = ValueNotifier(record.consentCurrent);
    // 崩溃上报与联网同一条同意口径：未同意当前版本须知之前不发；用户中途
    // 同意后由下面的同步改写，应用根部的状态与这里的开关保持一致。
    CrashLog.consentAllowed = record.consentCurrent;
    if (entry == OnboardingEntry.home) return;
    _onboarding = OnboardingController(
      store: store,
      entry: entry,
      record: record,
      signedIn: widget.signedIn,
      reportingEnabled: widget.reportingEnabled,
    )..addListener(_onOnboardingChanged);
    // 引导不读数据库：首帧显示引导，原生启动图到现在就让位，开库在后台继续。
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => FirstFrameGate.release(),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _onboarding?.removeListener(_onOnboardingChanged);
    _onboarding?.dispose();
    _networkAllowed.dispose();
    // 传进来的实例归 main 或调用方管；应用自己兜底建的那个才在这里释放。
    if (_themeMode != widget.themeMode) _themeMode.dispose();
    if (_themeAccent != widget.themeAccent) _themeAccent.dispose();
    super.dispose();
  }

  /// 引导状态变化：同步联网开关；走完之后让应用根部重建一次，把首页换回来
  /// 并让页面开始等首屏数据。
  void _onOnboardingChanged() {
    final controller = _onboarding;
    if (controller == null) return;
    final wasAllowed = _networkAllowed.value;
    if (wasAllowed != controller.networkAllowed) {
      _networkAllowed.value = controller.networkAllowed;
      CrashLog.consentAllowed = controller.networkAllowed;
      if (!wasAllowed && controller.networkAllowed) {
        _resumeSyncAfterConsent();
      }
    }
    if (controller.finished && mounted) {
      setState(() {});
      _reportAfterOnboarding();
    }
  }

  /// 同意用户须知之后补一次自动同步调度与索引补算。
  ///
  /// 应用启动时同意之前的自动同步被跳过；须知更新时本机库已经登录
  /// 并可能积着待推送的提交，同意之后要接着推，不必等下一次启动。
  void _resumeSyncAfterConsent({bool reportActive = false}) {
    final scope = _scopeKey.currentState;
    if (scope == null || !_networkAllowed.value) return;
    unawaited(
      scope.ready
          .then((_) {
            if (!mounted || !_networkAllowed.value) return;
            scope.resumeAfterConsent(reportActive: reportActive);
          })
          .catchError((Object _) {
            // 同步与索引维护自己写诊断；这里只收住异步流程上的异常。
          }),
    );
  }

  /// 引导走完之后补一次每日活跃上报。
  ///
  /// 同意时只把说明状态与开关写进设备文件，不发请求；上报要在首页接上之后
  /// 才发出第一次上报，失败由服务静默写诊断。
  void _reportAfterOnboarding() {
    final scope = _scopeKey.currentState;
    if (scope == null || !_networkAllowed.value) return;
    unawaited(
      scope.ready
          .then((_) async {
            if (!mounted || !_networkAllowed.value) return;
            await scope.accountServices.activeReport.reportIfDue();
          })
          .catchError((Object _, StackTrace _) {
            // 上报服务自己写诊断；这里只收住异步流程上的异常。
          }),
    );
  }

  /// 回到前台时补一次每日活跃上报：启动时离线、失败两次后网络才恢复，或者在
  /// 后台跨过服务端自然日时，不必等到下次启动或再次记录新功能。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final scope = _scopeKey.currentState;
    if (scope == null || !_networkAllowed.value) return;
    unawaited(
      scope.ready
          .then((_) async {
            if (!mounted || !_networkAllowed.value) return;
            await scope.accountServices.activeReport.reportIfDue();
          })
          .catchError((Object _, StackTrace _) {
            // 上报服务自己写诊断；这里只收住异步流程上的异常。
          }),
    );
  }

  /// 设置页与账号页的同意入口：写当前版本的同意状态，并立即恢复联网维护任务。
  Future<void> _agreeToTerms() async {
    final store = _onboardingStore;
    if (store == null) return;
    final wasAllowed = _networkAllowed.value;
    final record =
        _onboarding?.record ??
        widget.onboardingRecord ??
        const OnboardingRecord();
    await store.write(
      record.copyWith(
        completed: true,
        termsVersion: kTermsVersion,
        agreed: true,
      ),
    );
    _networkAllowed.value = true;
    CrashLog.consentAllowed = true;
    if (!wasAllowed && mounted) {
      _resumeSyncAfterConsent(reportActive: true);
    }
  }

  @override
  Future<bool> didPopRoute() async => _changingSpace;

  Future<void> _changeSpace(
    String id, {
    required bool adoptLocal,
    required bool deleteCurrent,
    String? label,
  }) async {
    if (id == _spaceId && !deleteCurrent && _spaceSwitchError == null) return;
    if (_changingSpace) throw StateError('正在切换本机空间');
    final spaces = widget.spaces!;
    final previousId = _spaceId;
    final hadPreviousDb = File(spaces.pathsFor(previousId).dbPath).existsSync();
    var deletedCurrent = false;
    if (mounted) {
      setState(() => _changingSpace = true);
    } else {
      _changingSpace = true;
    }
    try {
      await _scopeKey.currentState?.closeSpace();
      if (deleteCurrent) {
        await spaces.delete(previousId);
        deletedCurrent = true;
      }
      await spaces.open(id, adoptLocal: adoptLocal, label: label);
      _spaceSwitchError = null;
      _spaceSwitchTargetId = null;
      _spaceSwitchAdoptLocal = false;
      _spaceSwitchLabel = null;
      await _showSpace(id);
      // 换空间时原表单随页面卸载。新页面读到其他账号之后再决定是否进入外观。
      final onboarding = _onboarding;
      if (mounted &&
          onboarding != null &&
          !onboarding.finished &&
          !onboarding.termsOnly) {
        if (id == AppSpaces.local) {
          await onboarding.signedOut();
        } else {
          onboarding.updateSignedIn(true);
        }
      }
    } catch (error) {
      final previousDb = spaces.pathsFor(previousId).dbPath;
      // adoptLocal 成功时本机目录已经改名到目标空间；后续步骤失败后本机库
      // 不再存在，目标空间里已经有迁移过去的数据，不能回到空的本机空间冒充
      // 回滚，否则用户会看到空库并以为数据丢了。
      final adoptedLocal =
          adoptLocal &&
          id != previousId &&
          id != AppSpaces.local &&
          hadPreviousDb &&
          !File(previousDb).existsSync() &&
          File(spaces.pathsFor(id).dbPath).existsSync();
      final previousLost =
          deletedCurrent ||
          (deleteCurrent && hadPreviousDb && !File(previousDb).existsSync()) ||
          adoptedLocal;
      if (!previousLost) {
        // 删除未发生且原目录仍在时回到原空间，不在已删目录新建空库冒充回滚。
        await _showSpace(previousId);
      } else if (mounted) {
        setState(() {
          _spaceSwitchError = error;
          _spaceSwitchTargetId = id;
          _spaceSwitchAdoptLocal = adoptLocal;
          _spaceSwitchLabel = label;
        });
      }
      rethrow;
    } finally {
      if (mounted) {
        setState(() => _changingSpace = false);
      } else {
        _changingSpace = false;
      }
    }
  }

  Future<void> _recoverSpace(
    String id, {
    bool adoptLocal = false,
    String? label,
  }) async {
    if (_changingSpace || widget.spaces == null) return;
    setState(() => _changingSpace = true);
    try {
      await widget.spaces!.open(id, adoptLocal: adoptLocal, label: label);
      _spaceSwitchError = null;
      _spaceSwitchTargetId = null;
      _spaceSwitchAdoptLocal = false;
      _spaceSwitchLabel = null;
      await _showSpace(id);
    } catch (error) {
      if (mounted) {
        setState(() {
          _spaceSwitchError = error;
          _spaceSwitchTargetId = id;
          _spaceSwitchAdoptLocal = adoptLocal;
          _spaceSwitchLabel = label;
        });
      }
    } finally {
      if (mounted) setState(() => _changingSpace = false);
    }
  }

  Future<void> _showSpace(String id) async {
    final dir = widget.spaces!.pathsFor(id).filesDir;
    final (mode, accent) = await (
      ThemePreferenceController.loadMode(ThemePreferenceStore.mode(dir)),
      ThemePreferenceController.loadAccent(ThemePreferenceStore.accent(dir)),
    ).wait;
    if (!mounted) {
      mode.dispose();
      accent.dispose();
      return;
    }
    final oldMode = _themeMode;
    final oldAccent = _themeAccent;
    setState(() {
      _spaceId = id;
      _themeMode = mode;
      _themeAccent = accent;
      _afterSpaceSwitch = true;
      _scopeKey = GlobalKey<AppScopeState>();
      _navigator = GlobalKey<NavigatorState>();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (oldMode != widget.themeMode) oldMode.dispose();
      if (oldAccent != widget.themeAccent) oldAccent.dispose();
    });
  }

  @override
  Widget build(BuildContext context) {
    // 旧空间延迟返回的消费请求不能交给新登录的账号确认。
    final owner = _scopeKey;
    // 只有完整两步会遮住首页：须知改版在首页上补同意，首页照常先显示。
    final showingOnboarding =
        _onboarding != null &&
        !_onboarding!.finished &&
        _onboarding!.entry == OnboardingEntry.full;
    return ListenableBuilder(
      listenable: Listenable.merge([_themeMode, _themeAccent]),
      builder: (context, _) {
        final accent = _themeAccent.value;
        final material = materialThemesFor(accent);
        final foruiThemes = foruiThemesFor(accent);
        final switchError = _spaceSwitchError;
        if (switchError != null && widget.spaces != null) {
          return MaterialApp(
            key: const ValueKey('space-recovery'),
            title: '知新',
            debugShowCheckedModeBanner: false,
            scrollBehavior: const ZhixinScrollBehavior(),
            theme: material[Brightness.light],
            darkTheme: material[Brightness.dark],
            themeMode: _themeMode.value,
            themeAnimationDuration: Duration.zero,
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('zh', 'CN')],
            localizationsDelegates: const [
              ...GlobalMaterialLocalizations.delegates,
              forui.FLocalizations.delegate,
            ],
            builder: (context, child) => forui.FTheme(
              data: foruiThemes[Theme.of(context).brightness]!,
              child: ZhixinToaster(
                child: SpaceSwitchScope(
                  switching: _changingSpace,
                  child: Stack(
                    children: [
                      AbsorbPointer(absorbing: _changingSpace, child: child!),
                      if (_changingSpace)
                        const ModalBarrier(dismissible: false),
                    ],
                  ),
                ),
              ),
            ),
            home: SpaceSwitchGuard(
              child: _SpaceRecoveryPage(
                error: switchError,
                targetSpaceId: _spaceSwitchTargetId ?? AppSpaces.local,
                spaces: widget.spaces!,
                busy: _changingSpace,
                onRetryTarget: () => _recoverSpace(
                  _spaceSwitchTargetId ?? AppSpaces.local,
                  adoptLocal: _spaceSwitchAdoptLocal,
                  label: _spaceSwitchLabel,
                ),
                onOpenLocal: () => _recoverSpace(AppSpaces.local),
                onSelectSpace: (spaceId) => _recoverSpace(spaceId),
              ),
            ),
          );
        }
        return MaterialApp(
          key: ObjectKey(_scopeKey),
          navigatorKey: _navigator,
          title: '知新',
          debugShowCheckedModeBanner: false,
          scrollBehavior: const ZhixinScrollBehavior(),
          theme: material[Brightness.light],
          // 深浅色跟随系统，设置页可以把外观固定成浅色或深色；主题色另有
          // 六个选项，深浅两套各有一份主色，其余色值不随主题色改变。
          darkTheme: material[Brightness.dark],
          themeMode: _themeMode.value,
          // 界面的底色、卡片与文字读 Forui 主题，深浅色在切换那一刻已经换好；
          // Material 的主题只影响开关、对话框与日期选择器。默认的 200 毫秒动画
          // 会让整棵树按帧重建约 12 帧，深色与浅色因此像在卡；Forui 一侧本来就是
          // 瞬时切换，两套主题一起瞬时换，帧数从十几帧收到一两帧，观感也一致。
          themeAnimationDuration: Duration.zero,
          // 界面是中文的，Material 自带的日期选择、长按菜单等也跟着走中文。
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            forui.FLocalizations.delegate,
          ],
          // FTheme 放到 AppScope 外面：应用根自己的加载与出错页也要用同一套
          // Forui 主题，ZhixinToaster 则包住整个导航树按当前页场景定位短提示。
          builder: (context, child) => forui.FTheme(
            data: foruiThemes[Theme.of(context).brightness]!,
            child: ZhixinToaster(
              child: NarrowWindowGuard(
                child: LandscapeTopInset(
                  child: AppScope(
                    key: owner,
                    confirmSpend: (request) => _confirmSpend(owner, request),
                    spaces: widget.spaces,
                    spaceId: _spaceId,
                    changeSpace: widget.spaces == null ? null : _changeSpace,
                    serverClientFactory: widget.serverClientFactory,
                    crashLog: widget.crashLog,
                    ai: widget.ai,
                    clock: widget.clock,
                    themeMode: _themeMode,
                    themeAccent: _themeAccent,
                    // 有引导装配时才加这层开关；测试等没有引导的装配保持原来的样子。
                    networkAllowed: _onboardingStore == null
                        ? null
                        : _networkAllowed,
                    onAgreeTerms: _onboardingStore == null
                        ? null
                        : _agreeToTerms,
                    updates: widget.updates,
                    onAccountNotice: (notice) {
                      _pendingAccountNotice = notice.isEmpty ? null : notice;
                    },
                    onTakeAccountNotice: () {
                      final notice = _pendingAccountNotice;
                      _pendingAccountNotice = null;
                      return notice ?? '';
                    },
                    // 完整引导只需要本地状态：先不等开库，第一帧就能显示登录页；
                    // 在首页补同意时首页本身要等数据，照常等。
                    waitForData: !showingOnboarding,
                    afterSpaceSwitch: _afterSpaceSwitch,
                    child: SpaceSwitchScope(
                      switching: _changingSpace,
                      child: Stack(
                        children: [
                          AbsorbPointer(
                            absorbing: _changingSpace,
                            child: child!,
                          ),
                          if (_changingSpace)
                            const ModalBarrier(dismissible: false),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 返回拦截放在具体路由的页面子树里；包在这里的是 home 路由里的
          // 内容，才有 ModalRoute 祖先供 PopScope 注册。
          home: SpaceSwitchGuard(child: _AppHome(onboarding: _onboarding)),
        );
      },
    );
  }
}

/// 未完成引导时显示引导页，完成后显示首页。须知更新时在首页重新征求同意。
///
/// 不把引导做成压在首页之上的路由：`HomeShell` 的首次说明与更新检查在页面
/// 一建起来就会安排，做成路由会让它们在用户同意之前先跑。
class _AppHome extends StatelessWidget {
  const _AppHome({this.onboarding});

  final OnboardingController? onboarding;

  @override
  Widget build(BuildContext context) {
    final controller = onboarding;
    if (controller == null) return const HomeShell();
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.termsOnly) return _ConsentOnHome(controller: controller);
        if (controller.finished) return const HomeShell();
        return OnboardingPage(controller: controller);
      },
    );
  }
}

/// 原空间已删除而新空间尚未打开时的恢复入口：不在已删目录新建空库，供用户重试或选别的空间。
class _SpaceRecoveryPage extends StatefulWidget {
  const _SpaceRecoveryPage({
    required this.error,
    required this.targetSpaceId,
    required this.spaces,
    required this.busy,
    required this.onRetryTarget,
    required this.onOpenLocal,
    required this.onSelectSpace,
  });

  final Object error;
  final String targetSpaceId;
  final AppSpaces spaces;
  final bool busy;
  final Future<void> Function() onRetryTarget;
  final Future<void> Function() onOpenLocal;
  final Future<void> Function(String id) onSelectSpace;

  @override
  State<_SpaceRecoveryPage> createState() => _SpaceRecoveryPageState();
}

class _SpaceRecoveryPageState extends State<_SpaceRecoveryPage> {
  List<LocalSpace> _available = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadAvailable());
  }

  Future<void> _loadAvailable() async {
    try {
      final list = await widget.spaces.list();
      if (!mounted) return;
      setState(() => _available = list);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final candidates = [
      for (final space in _available)
        if (space.id != widget.targetSpaceId && space.id != AppSpaces.local)
          space,
    ];
    return forui.FScaffold(
      childPad: false,
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              padding: EdgeInsets.all(theme.space.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('本机空间未能打开', style: theme.text.titleLarge),
                  SizedBox(height: theme.space.sm),
                  Text(
                    '原有空间已删除，或本机空间已迁移到账号空间，打开目标空间时出现文件错误。已经删除或迁移的目录不会重新建空库；可以重试打开目标空间，或改用设备上的其它可用空间。',
                    style: theme.text.bodyMedium.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                  SizedBox(height: theme.space.md),
                  forui.FCard(
                    child: Text(
                      '错误：${CrashLog.describe(widget.error)}',
                      style: theme.text.bodySmall,
                    ),
                  ),
                  SizedBox(height: theme.space.md),
                  forui.FButton(
                    onPress: widget.busy
                        ? null
                        : () => unawaited(widget.onRetryTarget()),
                    child: Text(widget.busy ? '正在打开…' : '重试打开目标空间'),
                  ),
                  if (widget.targetSpaceId != AppSpaces.local) ...[
                    SizedBox(height: theme.space.sm),
                    forui.FButton(
                      variant: forui.FButtonVariant.secondary,
                      onPress: widget.busy
                          ? null
                          : () => unawaited(widget.onOpenLocal()),
                      child: const Text('使用本机空间'),
                    ),
                  ],
                  for (final space in candidates) ...[
                    SizedBox(height: theme.space.sm),
                    forui.FButton(
                      variant: forui.FButtonVariant.secondary,
                      onPress: widget.busy
                          ? null
                          : () => unawaited(widget.onSelectSpace(space.id)),
                      child: Text('打开「${space.label}」'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 首页上的补同意：首页照常显示，首帧之后再弹同意对话框。
///
/// 须知改版走这一条，首页在同意之前不联网（`networkAllowed` 为假），
/// 用户可以选择“同意并继续”或“暂时退出”。
class _ConsentOnHome extends StatefulWidget {
  const _ConsentOnHome({required this.controller});

  final OnboardingController controller;

  @override
  State<_ConsentOnHome> createState() => _ConsentOnHomeState();
}

class _ConsentOnHomeState extends State<_ConsentOnHome> {
  bool _asked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
  }

  Future<void> _ask() async {
    if (_asked || !mounted) return;
    _asked = true;
    if (widget.controller.record.consentCurrent) return;
    try {
      await ensureOnboardingConsent(
        context,
        controller: widget.controller,
        report: true,
        finish: true,
      );
      // 同意后补记引导完成状态，避免下次启动再次进入登录页。
      if (!widget.controller.finished &&
          widget.controller.record.termsVersion >= kTermsVersion) {
        await widget.controller.finish();
      }
    } catch (_) {
      // 同意状态写不进去时保持未联网，设置页的同意入口可以再试一次。
    }
  }

  @override
  Widget build(BuildContext context) => const HomeShell();
}

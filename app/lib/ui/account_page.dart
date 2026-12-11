import 'dart:async';

import 'package:flutter/services.dart'
    show
        FilteringTextInputFormatter,
        LengthLimitingTextInputFormatter,
        TextInput;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_switch.dart';
import 'zhixin_dialog.dart';
import '../platform/app_paths.dart' show LocalSpace;

import '../app_scope.dart';
import '../application/account_actions.dart';
import '../application/account_service.dart';
import '../application/account_summary.dart';
import '../application/prefetch_results.dart';
import '../application/prefetch_service.dart';
import '../application/sync_flow.dart';
import '../application/sync_service.dart';
import '../domain/models/account_models.dart' show AccountIdentity;
import '../domain/models/server_models.dart' show ServerQuota;
import 'account_dialogs.dart';
import 'account_login_form.dart';
import 'navigation.dart';
import 'quota_purchase_panel.dart';
import 'quota_text.dart';
import 'cloud_sync_prompts.dart';
import 'copy.dart';
import 'failure_feedback.dart';
import 'format.dart';
import 'haptics.dart';
import 'zhixin_header.dart';
import 'workspace_widgets.dart';
import 'zhixin_form.dart';
import 'zhixin_toast.dart';

part 'account_sections.dart';

/// 账号与云同步：登录注册、同步状态与云端数据操作。
///
/// 账号是可选项：不登录时应用完全在本机运行；登录之后才开启云端备份、按提交
/// 的增量同步与“知新服务”模型来源（ADR-0008）。
class AccountPage extends StatefulWidget {
  const AccountPage({
    super.key,
    this.initialReset = false,
    this.initialIdentifier = '',
  });

  /// 打开时直接显示找回密码的表单，不再显示登录卡与账号页的其他区块。
  ///
  /// 首次启动引导的“忘记密码”走这里：用户点一次就落在重设表单上，不必进了
  /// 账号页再找一次入口，也看不到设备名册、云端数据与退出登录这些与引导无关
  /// 的内容。
  final bool initialReset;

  /// 找回密码表单预填的邮箱；为空时留空。引导的登录页已经填过邮箱，带过来省一次
  /// 输入。
  final String initialIdentifier;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  final _identifier = TextEditingController();
  final _verifyCode = TextEditingController();
  final _resetCode = TextEditingController();
  final _newPassword = TextEditingController();

  /// 账号页唯一的竖直滚动视图：详情骨架接上它，状态栏点击时可以回到顶部。
  final _scroll = ScrollController();

  AccountSnapshot? _snapshot;
  SyncStatus? _sync;
  ServerQuota? _quota;
  List<LocalSpace> _spaces = const [];
  bool _loading = true;

  /// 登录卡与找回密码卡之间的切换；验证码发出之后在同一个位置继续输入。
  bool _showReset = false;

  /// 八类流程共用的操作状态：谁在跑、验证码属于哪一次流程、重发还要等多久。
  ///
  /// 状态与顺序都在应用层（[AccountActions]），页面只读 [AccountActionState] 决定
  /// 按钮可用与输入框是否出现（A30）。
  late AccountActions _actions;

  AccountActionState get _state => _actions.state;

  /// 页面顶部的一次性说明：失败用就地说明，成功用一行小字。
  /// 账号操作失败时的就地说明；成功的结果交给短提示。
  String? _notice;

  /// 失败说明旁边可用的重试动作；成功说明与不需要重试的说明为空。
  VoidCallback? _noticeRetry;

  /// 本机设备标识：设备一节按它给这一行标“本机”（ADR-0048）。
  String? _localDeviceId;

  bool _started = false;

  void _update(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  @override
  void initState() {
    super.initState();
    _showReset = widget.initialReset;
    if (widget.initialIdentifier.isNotEmpty) {
      _identifier.text = widget.initialIdentifier;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final scope = AppScope.of(context);
    _actions = AccountActions(
      account: scope.accountServices.account,
      sync: scope.accountServices.sync,
      clearAllData: (password) => scope.clearAllData(password: password),
      deleteLocalSpace: scope.deleteLocalSpace,
      onChanged: () => _update(() {}),
    );
    // 进入“我的”时已经在后台读过账号、同步状态与额度；先用这一份，
    // 这一次完整读取再把邮箱验证与额度刷新到最新。
    final prewarm = scope.prefetch.take<AccountPagePrewarm>(
      PrefetchKey.accountPage,
    );
    if (prewarm != null) {
      _snapshot = prewarm.snapshot;
      _sync = prewarm.sync;
      _quota = prewarm.quota;
      _loading = false;
    }
    _load();
  }

  @override
  void dispose() {
    _actions.dispose();
    _identifier.dispose();
    _verifyCode.dispose();
    _resetCode.dispose();
    _newPassword.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 账号摘要的唯一读取入口：账号页顺带核对一次登录方式并读今日额度。
  AccountSummaryReader get _reader {
    final services = AppScope.of(context).accountServices;
    return AccountSummaryReader(account: services.account, sync: services.sync);
  }

  /// 读账号摘要、本机空间并刷新页面。
  ///
  /// [keepNotice] 为真时读取失败只记诊断、不改页面提示：这类读取跟在一次操作
  /// 之后，刚给出的结论比后台读取失败更该留在页面上。
  Future<void> _load({bool keepNotice = false}) async {
    final scope = AppScope.of(context);
    try {
      final summary = await _reader.read(refresh: true, withQuota: true);
      final spaces = await scope.spaces?.list() ?? const <LocalSpace>[];
      if (!mounted) return;
      _update(() {
        _spaces = spaces;
        _snapshot = summary.snapshot;
        _sync = summary.sync;
        // 这一次没读到额度时保留上一次的数字：瞬时失败不该把已经读到的额度清空，
        // 否则页面看起来像额度没了。
        _quota = summary.quota ?? _quota;
        _localDeviceId = summary.localDeviceId;
        _loading = false;
      });
    } catch (error, stack) {
      if (!mounted) return;
      if (keepNotice) {
        _update(() => _loading = false);
        return;
      }
      _update(() {
        _loading = false;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '读取账号状态',
          kind: 'account_load',
          kept: '本机记录与登录状态没有改动',
          next: '可以稍后再试',
        );
      });
    }
  }

  void _report(String message, {bool failed = false, VoidCallback? retry}) {
    // 一次性的结果只给短提示：它不占版面，也不会在页面上留到下一次操作。
    if (!failed) {
      _update(() {
        _notice = null;
        _noticeRetry = null;
      });
      showToast(context, message);
      return;
    }
    _update(() {
      _notice = message;
      _noticeRetry = retry;
    });
  }

  /// 登录表单成功之后收尾：本机模式下登录会换空间，整棵子树重建，这一页随之
  /// 卸载，不再改它的状态；不换空间时报告成功并重读账号。
  Future<void> _signedIn(
    AccountSnapshot result, {
    required bool register,
  }) async {
    if (!mounted) return;
    if (AppScope.of(context).managesSpaces) return;
    _actions.clearCode();
    _showReset = false;
    final identifier = _identifier.text.trim();
    _report(
      '${register ? '注册并登录' : '登录'}成功：${result.displayLabel.isEmpty ? identifier : result.displayLabel}；'
      '云端备份与知新服务已经可用，需要时点“立即同步”把本机记录同步到这个账号',
    );
    await _load();
  }

  /// 需要确认的第一条登录方式；都确认过时为 null。
  AccountIdentity? get _unverifiedIdentity {
    for (final identity
        in _snapshot?.profile?.identities ?? const <AccountIdentity>[]) {
      if (!identity.verified) return identity;
    }
    return null;
  }

  /// 一次账号操作的收尾：操作状态、成功说明与统一的失败说明。
  ///
  /// 业务顺序与影响说明都在应用层（[AccountActions]），页面只在这里渲染结果；
  /// [retry] 是失败说明旁边可以再点一次的动作。
  Future<void> _run(
    AccountAction action,
    Future<AccountActionResult?> Function() body, {
    VoidCallback? retry,
  }) async {
    if (_state.busy) return;
    _actions.begin(action);
    try {
      final result = await body();
      if (!mounted || result == null) return;
      _report(
        result.message,
        failed: result.failed,
        retry: result.failed ? retry : null,
      );
      if (result.clearDigestMismatch) {
        _update(() => _sync = _sync?.withDigestMismatch(false));
      }
      if (result.reload) await _load(keepNotice: true);
    } catch (error, stack) {
      if (!mounted) return;
      final copy = accountActionCopy(action);
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: copy.action,
          kind: copy.kind,
          kept: copy.kept,
          next: copy.next,
        ),
        failed: true,
        retry: retry,
      );
      // 发送验证码被限流时要按服务端给的秒数继续禁用按钮。
      _actions.cooldownFrom(error);
    } finally {
      _actions.end();
    }
  }

  Future<void> _sendVerification() async {
    if (_state.busy || _state.cooling) return;
    final identity = _unverifiedIdentity;
    if (identity == null) {
      _report('这个账号的登录方式都已经确认过');
      return;
    }
    await _run(
      AccountAction.sendIdentityCode,
      () => _actions.sendIdentityCode(
        identityId: identity.id,
        identifier: identity.identifier,
      ),
    );
  }

  Future<void> _confirmVerification() async {
    if (_state.busy) return;
    final identity = _unverifiedIdentity;
    if (identity == null) return;
    final code = _verifyCode.text.trim();
    await _run(AccountAction.confirmIdentity, () async {
      final result = await _actions.confirmIdentity(
        identityId: identity.id,
        kindLabel: identity.kindLabel,
        code: code,
      );
      if (!result.failed) _verifyCode.clear();
      return result;
    });
  }

  Future<void> _sendResetCode() => _run(
    AccountAction.sendResetCode,
    () => _actions.sendResetCode(identifier: _identifier.text.trim()),
  );

  Future<void> _resetPassword() => _run(AccountAction.resetPassword, () async {
    final result = await _actions.resetPassword(
      identifier: _identifier.text.trim(),
      code: _resetCode.text.trim(),
      password: _newPassword.text,
    );
    // 成功之后清掉两个输入框并回到登录卡；失败时留在原处，输入的内容不丢。
    // 系统的密码管理器在这里收到“提交完成”，可以提示保存新密码。
    if (!result.failed) {
      TextInput.finishAutofillContext();
      _newPassword.clear();
      _resetCode.clear();
      _showReset = false;
    }
    return result;
  });

  /// 立即同步：确认顺序与执行在 [SyncFlow] 里，页面只提供确认框与结论文案。
  Future<void> _syncNow() => _run(AccountAction.sync, () async {
    final flow = await AppScope.of(context).accountServices.sync.flow
        .run(confirm: (confirmation) => confirmSyncStep(context, confirmation));
    ZhixinHaptics.medium();
    if (!mounted) return null;
    // 同步结束之后先就地更新“待修复”标记，再给结论：完整状态由随后的重读补齐，
    // 提示与状态卡不会在几帧里互相矛盾（ADR-0045）。
    if (flow.digestMismatch case final mismatch?) {
      _update(() => _sync = _sync?.withDigestMismatch(mismatch));
    }
    return AccountActionResult.ok(syncResultNotice(flow), reload: true);
  });

  /// 摘要不一致时的唯一修复入口：以本机为准重建云端。
  ///
  /// 清空账号的提交序列之后从 0 开始整份上传，不需要先分辨哪边多、哪边少，也不
  /// 会留下删不掉的行（过度设计审查 3.4）。确认框同时要求输入当前密码；失败时
  /// 云端与本机都不清空，已经上传的部分保留。
  Future<void> _rebuildCloudFromLocal() async {
    if (_state.busy) return;
    final password = await askDestructiveActionPassword(
      context,
      title: '以本机为准重建云端',
      message:
          '会清空这个账号在服务端的提交序列、快照、设备名册与命名版本，再把本机'
          '当前的记录整份上传为新的基线。云端备份与附件不受影响；其他设备下一次'
          '同步时会按首次同步重新上传它们本机的内容。操作不可撤销，需要输入当前密码。',
      confirmLabel: '重建云端',
    );
    if (password == null || !mounted) return;
    await _run(
      AccountAction.rebuildCloud,
      () => _actions.rebuildCloud(password: password),
    );
  }

  Future<void> _logout() async {
    if (_state.busy) return;
    final scope = AppScope.of(context);
    final managesSpaces = scope.managesSpaces;
    final deleteSpace = !managesSpaces
        ? false
        : await showZhixinDialog<bool>(
            context: context,
            builder: (context) => ZhixinDialogLayout(
              title: const Text('退出登录'),
              content: const Text('退出后打开本机空间。可以保留这个账号在此设备上的数据，或在退出时一起删除。'),
              actions: [
                cancelZhixinButton(context),
                forui.FButton(
                  variant: forui.FButtonVariant.destructive,
                  onPress: () => Navigator.of(context).pop(true),
                  child: const Text('退出并删除本机数据'),
                ),
                forui.FButton(
                  onPress: () => Navigator.of(context).pop(false),
                  child: const Text('退出并保留数据'),
                ),
              ],
            ),
          );
    if (deleteSpace == null || !mounted) return;
    await _run(
      AccountAction.logout,
      () => _actions.logout(
        deleteSpace: deleteSpace,
        managesSpaces: managesSpaces,
      ),
    );
  }

  Future<void> _clearAllData() async {
    if (_state.busy) return;
    final password = await askDestructiveActionPassword(
      context,
      title: '清除全部数据',
      message:
          '会清空当前本机空间的记录、附件、历史和设置，以及这个账号在服务端的数据。账号与登录状态保留。'
          '其他设备会在下次同步时重新上传它们的记录。要彻底清空，请先在其他设备退出登录或分别清除。',
      confirmLabel: '清除',
    );
    if (password == null || !mounted) return;
    final managesSpaces = AppScope.of(context).managesSpaces;
    await _run(
      AccountAction.clearAllData,
      () =>
          _actions.clearData(password: password, managesSpaces: managesSpaces),
      retry: _clearAllData,
    );
  }

  Future<void> _deleteAccount() async {
    if (_state.busy) return;
    // 即刻收按账号标识记余额，删号之后这份积分无人可用：确认删除之前先读一次
    // 余额；读不到按未知处理，不拿 0 去说明剩余积分，也不阻塞删除。
    final balancePoints = await _actions.remainingPointsBeforeDelete(
      contactVerified: _snapshot?.contactVerified ?? false,
    );
    if (!mounted) return;
    final password = await askDeleteAccountPassword(
      context,
      remainingPoints: balancePoints,
    );
    if (password == null || !mounted) return;
    final managesSpaces = AppScope.of(context).managesSpaces;
    await _run(
      AccountAction.deleteAccount,
      () => _actions.deleteAccount(
        password: password,
        managesSpaces: managesSpaces,
      ),
    );
  }

  Future<void> _setAutoSync(bool value) async {
    if (value) {
      final confirmed = await confirmEnableAutoSync(
        context,
        accountLabel: _snapshot?.displayLabel ?? '',
      );
      if (!confirmed || !mounted) return;
    }
    final account = AppScope.of(context).accountServices.account;
    try {
      // 快照由服务保存之后给出：页面不再自己拼一份，登录方式与额度入口都还在。
      final snapshot = await account.withAutoSync(value);
      if (!mounted) return;
      _update(() => _snapshot = snapshot);
      if (value) {
        await AppScope.of(context).accountServices.sync
            .schedule(delay: const Duration(seconds: 1));
      }
    } catch (error, stack) {
      if (!mounted) return;
      _report(
        describeFailure(
          context,
          error,
          stack,
          action: '保存自动同步设置',
          kind: 'account_autosync',
          kept: '自动同步保持原样',
          next: retryNext,
        ),
        failed: true,
      );
    }
  }

  Future<void> _deleteLocalSpace(LocalSpace space) async {
    final scope = AppScope.of(context);
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除本机空间',
      content: Text('删除“${space.label}”在这台设备上的记录、历史、附件与设置。请先导出需要保留的数据包。'),
      confirmLabel: '删除本机空间',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _run(
      AccountAction.deleteLocalSpace,
      () =>
          _actions.deleteLocalSpaceById(spaceId: space.id, label: space.label),
    );
    // 删掉的是别的空间：当前空间的内容不变，不需要重读；当前空间在应用根里换掉。
    if (mounted && space.id != scope.spaceId) {
      unawaited(_load(keepNotice: true));
    }
  }

  /// 改一台设备的别名：输入 0–64 个字符，确定之后保存并刷新列表。
  ///
  /// 取消不改动；失败按统一的失败说明提示，同步缓存保持原样（ADR-0048）。
  Future<void> _renameDevice(SyncRosterDevice device) async {
    if (_state.busy) return;
    final alias = await promptDeviceAlias(
      context,
      currentAlias: device.trimmedAlias,
    );
    if (alias == null || !mounted) return;
    // 改名接口已经替换缓存里这一行，结论给出后的重绘就带出新别名。
    await _run(
      AccountAction.renameDevice,
      () => _actions.renameDevice(deviceId: device.deviceId, alias: alias),
    );
  }

  /// 从引导直接打开找回密码：只留这一张卡，不显示本机空间、账号状态与页尾说明。
  bool get _focusedReset => widget.initialReset && !_isSignedIn;

  bool get _isSignedIn => _snapshot?.signedIn ?? false;

  /// 从引导直接打开时标题跟着卡片走；正常从“我的”进来，未登录时标题就是“登录”，
  /// 登录之后才是账号与云同步；未登录时切到找回密码，标题也跟着换。
  String get _title {
    if (!_isSignedIn) return _showReset ? '找回密码' : '登录';
    return '账号与云同步';
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      header: ZhixinHeader(title: Text(_title), showBack: true),
      primaryScrollController: _scroll,
      // 首读期间保留标题栏，内容用与卡片同高的骨架占位；读完之后内容淡入，
      // 骨架与正文的替换不在同一帧里整块换掉。
      child: Builder(
        builder: (context) => FadeIn(
          trigger: _loading,
          playOnInit: false,
          rise: false,
          child: _loading
              ? ListView(
                  controller: _scroll,
                  padding: theme.space.scrollInsets(context, bottom: 96),
                  children: const [ListSkeleton(rows: 3, rowHeight: 96)],
                )
              : _content(context),
        ),
      ),
    );
  }
}

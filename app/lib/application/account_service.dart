import 'dart:async';
import 'dart:io';

import '../domain/models/user_format_exception.dart';
import '../domain/rules/schema_version.dart';

import '../ai/llm_config.dart';
import '../data/cloud/account_store.dart';
import '../domain/models/account_models.dart';
import '../data/cloud/device_preferences_store.dart';
import '../data/cloud/sync_preferences_store.dart';
import '../data/cloud/server_client.dart';
import '../domain/models/server_models.dart';
import '../domain/models/model_api_key.dart';
import '../domain/models/quota_purchase.dart';
import '../domain/models/model_usage.dart';
import '../domain/rules/uuid_v7.dart';
import 'embedding_client.dart';

typedef SavedAccount = ({String spaceId, String label, bool expired});

/// 还没有登录，或登录已经失效；需要用户重新登录之后才能继续。
class AccountSignedOut implements Exception {
  const AccountSignedOut();

  String get userMessage => '还没有登录，登录后可以使用云端备份、同步与知新服务';

  @override
  String toString() => userMessage;
}

/// 账号相关的配置问题，例如还没填服务地址；说明可以直接显示。
class AccountConfigException implements Exception {
  const AccountConfigException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 设置页与账号页读到的一份账号状态。
class AccountSnapshot {
  const AccountSnapshot({
    required this.serverBaseUrl,
    required this.session,
    required this.autoSync,
    this.profile,
    this.usesDefaultServer = false,
  });

  final String serverBaseUrl;
  final AccountSession? session;

  /// 账号的登录方式列表；资料还没读到时为空，界面按未读到的状态显示。
  final AccountProfile? profile;
  final bool autoSync;

  /// 地址还没有被改过，用的是编译时的默认值。
  final bool usesDefaultServer;

  bool get signedIn => session != null;

  /// 账号页与“我的”显示的一行：第一条登录方式的值。以后加头像时，图片地址也
  /// 从这里取，页面不用改结构。
  String get displayLabel => profile?.displayLabel ?? '';

  /// 至少有一种登录方式已经确认；没有确认时找回密码收不到验证码，托管额度与
  /// 云端写入也不开放。
  bool get contactVerified => profile?.contactVerified ?? false;

  /// 服务地址的一行说明：只在开发者页面里显示，账号页与“我的”不显示地址。
  String get serverLabel => serverBaseUrl.isEmpty
      ? '还没有填写服务地址'
      : (usesDefaultServer ? '默认地址：$serverBaseUrl' : serverBaseUrl);

  /// 复制一份快照，只替换给出的字段。
  ///
  /// 账号页保存开关这类小改动经服务层返回整份快照，页面不再自己拼一份只有几项
  /// 的快照：拼出来的那一份会把资料、登录方式与已验证状态一起丢掉（A1）。
  AccountSnapshot copyWith({
    String? serverBaseUrl,
    AccountSession? session,
    AccountProfile? profile,
    bool? autoSync,
    bool? usesDefaultServer,
  }) => AccountSnapshot(
    serverBaseUrl: serverBaseUrl ?? this.serverBaseUrl,
    session: session ?? this.session,
    profile: profile ?? this.profile,
    autoSync: autoSync ?? this.autoSync,
    usesDefaultServer: usesDefaultServer ?? this.usesDefaultServer,
  );
}

/// 账号与登录：注册、登录、刷新令牌、退出、删除账号与请求服务端清除数据。
///
/// 令牌只进 Android Keystore，服务地址由 [DevicePreferencesStore] 保存，
/// 自动同步与同步状态由 [SyncPreferencesStore] 按空间保存。所有需要登录的
/// 请求经 [call] 发出去，
/// 访问令牌过期时先刷新再重试一次；刷新失败说明登录已经失效，界面要求重登。
class AccountService {
  AccountService({
    required this.store,
    required this.devicePreferences,
    required this.syncPreferences,
    DateTime Function()? now,
    String? deviceName,
    this.clientFactory,
    this.onSyncStateCleared,
    this.acceptsSession,
    this.onSignedIn,
    this.onSignedOut,
    this.onSessionExpired,
    bool Function()? networkAllowed,
  }) : _now = now ?? DateTime.now,
       _deviceName = deviceName ?? '知新',
       _allowNetwork = networkAllowed;

  /// 注册与登录时带给服务端的设备名，只用于在服务端列出会话，不含个人信息。
  String get deviceName => _deviceName;

  final AccountStore store;
  final DevicePreferencesStore devicePreferences;
  final SyncPreferencesStore syncPreferences;
  final DateTime Function() _now;
  final String _deviceName;
  final bool Function()? _allowNetwork;

  bool get networkAllowed => _allowNetwork?.call() ?? true;

  /// 建服务端客户端的方式；测试注入进程内的假服务，生产留空。
  final ServerClientFactory? clientFactory;

  final _blobUploadLocks = <(int, String), Future<void>>{};

  // 同步和精细解析共用账号并发额度。服务端只保留两个分片会话。
  final _activeUploads = <Future<void>, ({int epoch, bool large})>{};

  Future<void> _waitForUploadSlot(
    int epoch,
    bool large,
    Future<void> gate,
    RequestCancelToken? cancel,
  ) async {
    while (true) {
      _ensureIdentityUnchanged(epoch);
      if (cancel?.isCancelled == true) throw const ServerProblem.cancelled();
      final active = _activeUploads.entries.where(
        (e) => e.value.epoch == epoch && e.key != gate,
      );
      final busy = active.length >= 4
          ? active
          : active.where((e) => e.value.large);
      if (active.length < 4 && (!large || busy.length < 2)) {
        _activeUploads[gate] = (epoch: epoch, large: large);
        return;
      }
      await Future.any<void>([
        for (final entry in busy) entry.key,
        if (cancel != null) cancel.whenCancelled,
      ]);
    }
  }

  /// 同一账号与附件哈希的上传在进程内串行执行，避免并发分片碰撞 409/404。
  /// 若等待过在途上传，进入临界区后会先复核远端是否已存在，避免重复上传。
  Future<void> ensureBlobUploaded(
    String hash,
    File file, {
    bool checkExistsFirst = true,
    void Function(int sent, int total)? onProgress,
    RequestCancelToken? cancelToken,
    void Function()? beforeSend,
  }) async {
    final epoch = _epoch;
    final key = (epoch, hash);
    var waited = false;
    while (true) {
      final active = _blobUploadLocks[key];
      if (active == null) break;
      waited = true;
      if (cancelToken == null) {
        await active;
      } else {
        if (cancelToken.isCancelled) {
          throw const ServerProblem.cancelled();
        }
        await Future.any<void>([
          active,
          cancelToken.whenCancelled.then<void>(
            (_) => throw const ServerProblem.cancelled(),
          ),
        ]);
      }
      _ensureIdentityUnchanged(epoch);
      beforeSend?.call();
    }
    final gate = Completer<void>();
    _blobUploadLocks[key] = gate.future;
    try {
      await call((client, token) async {
        _ensureIdentityUnchanged(epoch);
        beforeSend?.call();
        if (cancelToken?.isCancelled == true) {
          throw const ServerProblem.cancelled();
        }
        if (checkExistsFirst || waited) {
          final existing = await client.blobsExist(token, [
            hash,
          ], cancelToken: cancelToken);
          if (existing.contains(hash)) return;
        }
        _ensureIdentityUnchanged(epoch);
        beforeSend?.call();
        if (cancelToken?.isCancelled == true) {
          throw const ServerProblem.cancelled();
        }
        final large =
            await file.length() > ServerClient.resumableUploadThreshold;
        await _waitForUploadSlot(epoch, large, gate.future, cancelToken);
        _ensureIdentityUnchanged(epoch);
        beforeSend?.call();
        await client.blobUploadFile(
          token,
          hash,
          file,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
      });
    } finally {
      _activeUploads.remove(gate.future);
      if (!gate.isCompleted) gate.complete();
      if (identical(_blobUploadLocks[key], gate.future)) {
        _blobUploadLocks.remove(key);
      }
    }
  }

  /// 按同一客户端工厂打开一个调用实例；不缓存到账号会话里。
  ServerClient createClient(String baseUrl) =>
      clientFactory?.call(baseUrl) ?? ServerClient(baseUrl: baseUrl);

  /// 同步状态被清掉之后的回调：退出登录、删除账号、清除云端与重设密码都会
  /// 调用。同步服务用它把库里的推送位置改成不阻塞并保留位置，重新登录同一
  /// 账号时仍从原位置继续增量同步（同步方案 3.3）。
  final Future<void> Function()? onSyncStateCleared;

  /// 旧刷新令牌按同一次重试发送的安全窗口。
  ///
  /// 服务端对同一次刷新的重试宽限 60 秒，客户端留出余量后只在这段时间内复用
  /// 保存的刷新标识与旧刷新令牌；超过之后不再发送旧令牌，清掉会话要求重新登录。
  static const Duration refreshRetryWindow = AccountSession.refreshRetryWindow;

  /// 进行中的刷新任务，按身份代次、服务实例与账号区分。
  ///
  /// 同一身份的并发调用共享同一个任务；旧任务结束时只清除自己的登记，不会
  /// 误删新身份刚登记的任务。
  final Map<String, _RefreshFlight> _refreshes = {};
  ServerClient? _client;
  bool _disposed = false;
  bool _activating = false;
  bool get disposed => _disposed;

  /// 身份代次：切换服务实例、登录、退出、删除账号与重设密码时加一。
  ///
  /// 刷新与同步在开始时记下代次，完成时发现代次变了就丢弃这次结果，避免把
  /// 旧账号的令牌或位置写到新身份上。
  int _epoch = 0;

  /// 当前实例来源的缓存，避免在界面构建路径上反复读文件。
  String? _origin;

  final bool Function(AccountSession)? acceptsSession;
  final Future<void> Function(
    AccountSession,
    AccountProfile?, {
    required bool restoring,
  })?
  onSignedIn;
  final Future<void> Function(bool deleteSpace)? onSignedOut;
  final void Function()? onSessionExpired;

  int get identityEpoch => _epoch;

  final _syncChanges = StreamController<void>.broadcast();
  Stream<void> get syncSettingsChanges => _syncChanges.stream;
  void _notifySyncChanges() {
    if (!_syncChanges.isClosed) _syncChanges.add(null);
  }

  void _advanceEpoch() {
    _epoch++;
    _notifySyncChanges();
  }

  /// 清除凭据期间旧空间可能已关闭。只有发起清除的身份仍有效时，才能
  /// 通知应用切换或删除当前空间。
  Future<bool> _clearSession({bool all = false}) async {
    if (_disposed) return false;
    _advanceEpoch();
    final epoch = _epoch;
    await _serializeIdentityWrite(all ? store.clearAll : store.clear);
    return epoch == _epoch;
  }

  /// 网络往返期间身份代次变了：这次结果属于旧实例或旧账号，直接丢弃。
  void _ensureIdentityUnchanged(int epoch) {
    if (epoch != _epoch) throw const AccountSignedOut();
  }

  /// 当前实例的来源；会话与同步游标都按它与账号一起区分。
  ///
  /// 读出来之后缓存在内存里：界面会在构建与预读里同步式地取会话，如果每次都
  /// 落文件 I/O，测试的假异步区里这个 Future 不会推进，整条读取链就会停住。
  Future<String> serverOrigin() async {
    final cached = _origin;
    if (cached != null) return cached;
    final origin = ServerClient.originOf(await serverBaseUrl());
    _origin = origin;
    return origin;
  }

  /// 只读当前实例的会话：换了实例之后旧会话读不出来，按未登录处理。
  Future<AccountSession?> _readSession() async {
    if (_disposed || _activating) return null;
    final epoch = _epoch;
    final session = await store.read(origin: await serverOrigin());
    if (epoch != _epoch) return null;
    return session != null && (acceptsSession?.call(session) ?? true)
        ? session
        : null;
  }

  Future<AccountSnapshot> snapshot() async {
    final epoch = _epoch;
    final session = await _readSession();
    final baseUrl = await devicePreferences.serverBaseUrl();
    final autoSync = await syncPreferences.autoSync();
    final usesDefault = await devicePreferences.usesDefaultServerBaseUrl();
    final profile = session == null ? null : await _readProfile(session);
    if (session != null && _sessionUnusable(session)) {
      await _expireSession(epoch);
      return AccountSnapshot(
        serverBaseUrl: baseUrl,
        session: null,
        autoSync: autoSync,
        usesDefaultServer: usesDefault,
      );
    }
    return AccountSnapshot(
      serverBaseUrl: baseUrl,
      session: session,
      profile: profile,
      autoSync: autoSync,
      usesDefaultServer: usesDefault,
    );
  }

  Future<String> serverBaseUrl() => devicePreferences.serverBaseUrl();

  Future<bool> developerMode() => devicePreferences.developerMode();

  Future<void> setDeveloperMode(bool enabled) =>
      devicePreferences.setDeveloperMode(enabled);

  /// 先用无凭据请求确认目标实例就绪且支持当前协议与备份结构，再切换服务实例。
  ///
  /// 只有开发者页面可以切换实例，未开启开发者模式时直接拒绝。
  Future<void> configureServerBaseUrl(String value) async {
    if (!await developerMode()) {
      throw const AccountConfigException('请先开启开发者模式');
    }
    if (!networkAllowed) {
      throw const AccountConfigException('请先阅读并同意用户须知与隐私政策');
    }
    final epoch = _epoch;
    final address = ServerClient.normalizeBaseUrl(value);
    final uri = Uri.parse(address);
    if (uri.hasQuery || uri.hasFragment) {
      throw const UserFormatException('服务地址不能包含查询参数或片段');
    }
    try {
      await withServerClient(
        address,
        (candidate) async {
          final ready = await candidate.ready();
          if (!ready.ready || ready.schemaVersion <= 0) {
            throw const AccountConfigException('该地址没有可用的知新服务');
          }
          if (ready.protocolVersion != zhixinSyncProtocolVersion) {
            throw AccountConfigException(
              '该服务支持同步协议 ${ready.protocolVersion}，当前客户端使用 $zhixinSyncProtocolVersion',
            );
          }
          final issue = schemaVersionIssue(ready.schemaVersion);
          if (issue != null) throw AccountConfigException(issue);
        },
        clientFactory: clientFactory,
        disposeProvided: true,
      );
    } on FormatException {
      throw const AccountConfigException('该地址没有返回有效的知新服务就绪状态');
    } on ServerProblem catch (error) {
      if (error.code != 'offline') rethrow;
      throw AccountConfigException(error.userMessage);
    }
    if (!await developerMode()) {
      throw const AccountConfigException('请先开启开发者模式');
    }
    _ensureIdentityUnchanged(epoch);
    await setServerBaseUrl(address);
  }

  /// 保存服务地址；格式不合法时抛出 [FormatException]。
  ///
  /// 换到另一个实例时旧会话与同步游标都不再适用，直接清掉并暂停自动同步：
  /// 恢复自动同步之前要用户确认，避免把数据传到还没确认过的实例上。
  Future<void> setServerBaseUrl(String value) async {
    final normalized = ServerClient.normalizeBaseUrl(value);
    final previousOrigin = ServerClient.originOf(
      await devicePreferences.serverBaseUrl(),
    );
    final nextOrigin = ServerClient.originOf(normalized);
    _origin = nextOrigin;
    await devicePreferences.setServerBaseUrl(normalized);
    _client?.dispose();
    _client = null;
    if (previousOrigin == nextOrigin) return;
    if (!await _clearSession(all: true)) throw const AccountSignedOut();
    final signedOut = onSignedOut;
    if (signedOut != null) {
      await signedOut(false);
    } else {
      await _clearSyncState();
      await setAutoSync(false);
    }
  }

  Future<bool> autoSync() => syncPreferences.autoSync();

  Future<void> setAutoSync(bool value) async {
    await syncPreferences.setAutoSync(value);
    _notifySyncChanges();
  }

  /// 保存自动同步开关，返回保存之后的整份快照。
  ///
  /// 页面只接收这里的结果，不再用当前快照拼一份只含服务地址、会话、开关与默认
  /// 地址四项的快照：那样会把资料与登录方式列表变成空值，页面当场回到“登录方式
  /// 暂时无法读取”，额度购买入口也随之消失（A1）。
  Future<AccountSnapshot> withAutoSync(bool value) async {
    final current = await snapshot();
    await setAutoSync(value);
    return current.copyWith(autoSync: value);
  }

  /// 申请注册验证码。受理结果不区分邮箱是否已注册。
  Future<void> requestRegisterVerification(String identifier) async {
    final client = await _requireClient();
    await client.requestRegisterVerification(identifier.trim().toLowerCase());
  }

  /// 用邮箱验证码注册并登录当前设备；这种登录方式已经被占用时抛出 `identifier_taken`，
  /// 验证码不对或过期时抛出 `invalid_code`，这两种失败都不会建账号。
  ///
  /// [identifier] 是登录方式的值，服务端负责识别种类并规范化，现在只接受邮箱。
  Future<AccountSnapshot> register({
    required String identifier,
    required String password,
    required String code,
  }) async {
    final epoch = _epoch;
    final client = await _requireClient();
    final tokens = await client.register(
      identifier: identifier.trim().toLowerCase(),
      password: password,
      code: code,
      deviceName: _deviceName,
    );
    _ensureIdentityUnchanged(epoch);
    return _adopt(tokens, identifier);
  }

  Future<AccountSnapshot> login({
    required String identifier,
    required String password,
  }) async {
    final epoch = _epoch;
    final client = await _requireClient();
    final tokens = await client.login(
      identifier: identifier.trim().toLowerCase(),
      password: password,
      deviceName: _deviceName,
    );
    _ensureIdentityUnchanged(epoch);
    return _adopt(tokens, identifier);
  }

  /// 申请登录验证码。受理结果不区分邮箱是否已注册。
  Future<void> requestLoginVerification(String identifier) async {
    final client = await _requireClient();
    await client.requestLoginVerification(identifier.trim().toLowerCase());
  }

  /// 用发到邮箱的六位验证码登录当前设备；验证码不对或过期时抛出 `invalid_code`。
  ///
  /// 登录成功之后与密码登录一样接管会话、读一次账号资料；验证码用过即作废。
  Future<AccountSnapshot> loginWithCode({
    required String identifier,
    required String code,
  }) async {
    final epoch = _epoch;
    final client = await _requireClient();
    final tokens = await client.loginWithCode(
      identifier: identifier.trim().toLowerCase(),
      code: code.trim(),
      deviceName: _deviceName,
    );
    _ensureIdentityUnchanged(epoch);
    return _adopt(tokens, identifier);
  }

  /// 退出当前设备；服务端不可达时也要清掉本机会话。
  Future<void> logout({bool deleteSpace = false}) async {
    if (_disposed) return;
    final epoch = _epoch;
    final session = await _readSession();
    if (epoch != _epoch) return;
    if (session != null) {
      try {
        final client = await _requireClient();
        await client.logout(session.accessToken);
      } catch (_) {
        // 退出登录以本机为准：网络失败时服务端会话到期后自然失效。
      }
    }
    // 退出途中换了账号或实例：不能清掉新的登录状态。
    if (epoch != _epoch || !await _clearSession()) return;
    final signedOut = onSignedOut;
    if (signedOut != null) {
      await signedOut(deleteSpace);
    } else {
      // 没有空间切换入口时不换库，但同步状态与待执行的重试仍要一起清掉，
      // 否则退登之后后台还会按旧账号的位置继续推送。
      await _clearSyncState();
    }
  }

  /// 删除账号及其云端数据，并通知应用删除对应的本机空间。
  ///
  /// 服务端要求重新提交当前密码：密码错误时抛出 `invalid_credentials`，本机
  /// 会话与页面状态都不改动，也不刷新令牌重试，避免多消耗一次失败预算。
  Future<void> deleteAccount({required String password}) async {
    final epoch = _epoch;
    final session = await _requireSession();
    final client = await _requireClient();
    final fresh = await _fresh(session);
    final token = fresh.accessToken;
    _requireNetwork();
    try {
      await client.deleteMe(token, password: password);
    } on ServerProblem catch (error) {
      if (!error.isUnauthorized || error.code == 'invalid_credentials') rethrow;
      final retry = await _refreshStale(fresh);
      await client.deleteMe(retry.accessToken, password: password);
    }
    // 删除请求途中切了账号：不能清掉新会话，也不能当作旧账号已经删除。
    _ensureIdentityUnchanged(epoch);
    if (!await _clearSession()) throw const AccountSignedOut();
    final signedOut = onSignedOut;
    if (signedOut != null) {
      await signedOut(true);
    } else {
      await _clearSyncState();
    }
  }

  /// 清空账号的云端数据并保留会话，调用方随后重建当前本机空间。
  ///
  /// 清空之后服务端位置回到 0，下一次同步需要重新确认后再上传基线。上一次
  /// 清除还没结束时服务端返回 409 `conflict`，调用方按“稍后重试”处理。
  Future<void> clearCloudData({required String password}) async {
    final epoch = _epoch;
    await call<void>(
      (client, token) => client.deleteCloud(token, password: password),
    );
    _ensureIdentityUnchanged(epoch);
    if (onSignedOut == null) await _clearSyncState();
  }

  /// 读当前服务端的就绪状态与它接受的客户端 schema。
  Future<ServerReady> checkServer() async {
    final client = await _requireClient();
    return client.ready();
  }

  /// 重新读一次服务端的账号资料，刷新登录方式列表；网络失败时沿用本机记录。
  Future<AccountSnapshot> refreshAccount() async {
    final epoch = _epoch;
    final session = await _readSession();
    if (session == null) return snapshot();
    try {
      final remote = await call<ServerAccount>(
        (client, token) => client.me(token),
      );
      // 核对途中换了账号或实例：旧账号的资料不能写到新会话上。
      if (epoch != _epoch || remote.userId != session.userId) {
        return await snapshot();
      }
      final profile = AccountProfile.fromServer(
        remote,
        serverOrigin: session.serverOrigin,
      );
      await _serializeIdentityWrite(() async {
        _ensureIdentityUnchanged(epoch);
        await store.saveProfile(profile);
      });
      _ensureIdentityUnchanged(epoch);
      return AccountSnapshot(
        serverBaseUrl: await serverBaseUrl(),
        session: session,
        profile: profile,
        autoSync: await autoSync(),
        usesDefaultServer: await devicePreferences.usesDefaultServerBaseUrl(),
      );
    } catch (_) {
      // 资料是一次额外的核对，失败不影响本机已登录状态。
      return snapshot();
    }
  }

  /// 向账号登记的登录方式发重设验证码；账号不存在或还没确认时服务端也返回成功。
  Future<void> requestPasswordReset(String identifier) async {
    final client = await _requireClient();
    await client.requestPasswordReset(identifier);
  }

  /// 重设密码只作废对应邮箱的登录，不影响正在使用的其他账号。
  Future<void> resetPassword({
    required String identifier,
    required String code,
    required String newPassword,
  }) async {
    final epoch = _epoch;
    final client = await _requireClient();
    await client.resetPassword(
      identifier: identifier,
      code: code,
      newPassword: newPassword,
    );
    _ensureIdentityUnchanged(epoch);
    final email = identifier.trim().toLowerCase();
    final origin = ServerClient.originOf(client.baseUrl);
    final resetCurrent = await _serializeIdentityWrite(() async {
      final all = await store.accounts();
      _ensureIdentityUnchanged(epoch);
      bool matches(StoredAccount account) =>
          account.session.serverOrigin == origin && account.matches(email);
      all.others.removeWhere((_, account) => matches(account));
      final current = all.current;
      final reset = current != null && matches(current);
      if (reset) {
        _advanceEpoch();
        all.current = null;
      }
      await store.writeAccounts(all);
      return reset;
    });
    if (!resetCurrent || _disposed || _epoch != epoch + 1) return;
    final signedOut = onSignedOut;
    if (signedOut != null) {
      await signedOut(false);
    } else {
      await _clearSyncState();
    }
  }

  /// 当前账号的访问令牌，过期时先刷新。未登录或刷新失败时返回 null。
  Future<String?> accessTokenOrNull() async =>
      (await _hostedModelEndpoint())?.token;

  /// 发一次需要登录的请求；401 时刷新令牌后重试一次。
  Future<T> call<T>(
    Future<T> Function(ServerClient client, String token) action,
  ) async {
    final session = await _requireSession();
    final client = await _requireClient();
    final fresh = await _fresh(session);
    final token = fresh.accessToken;
    _requireNetwork();
    try {
      return await action(client, token);
    } on ServerProblem catch (error) {
      if (!error.isUnauthorized || error.code == 'invalid_credentials') rethrow;
      final retry = await _refreshStale(fresh);
      _requireNetwork();
      return action(client, retry.accessToken);
    }
  }

  /// 换账号或实例时丢弃旧身份的密钥响应，包括签发凭据和支付宝订单。
  Future<T> _callForCurrentIdentity<T>(
    Future<T> Function(ServerClient client, String token) action,
  ) {
    final epoch = _epoch;
    return call((client, token) async {
      _ensureIdentityUnchanged(epoch);
      try {
        return await action(client, token);
      } finally {
        _ensureIdentityUnchanged(epoch);
      }
    });
  }

  Future<List<ModelApiKey>> apiKeys() =>
      _callForCurrentIdentity((client, token) => client.apiKeys(token));

  Future<String> createApiKey({
    required String name,
    required String password,
  }) => _callForCurrentIdentity(
    (client, token) =>
        client.createApiKey(token, name: name, password: password),
  );

  Future<void> revokeApiKey(String id) => _callForCurrentIdentity(
    (client, token) => client.revokeApiKey(token, id),
  );

  Future<void> revokeAllApiKeys() => _callForCurrentIdentity(
    (client, token) => client.revokeAllApiKeys(token),
  );

  String apiKeyErrorMessage(Object error, {bool issuing = false}) {
    if (error is AccountSignedOut) return '请登录知新账号后管理 API Key';
    if (error is ServerProblem) {
      return switch (error.code) {
        'invalid_credentials' => '当前密码不正确，请重新输入',
        'conflict' when issuing => '有效密钥已达上限，请先撤销一把再申请',
        'offline' when issuing => '未收到签发结果，请刷新列表确认后再试',
        _ => error.userMessage,
      };
    }
    return issuing ? '未取得完整 API Key，请刷新列表确认后再试' : '无法管理 API Key，请稍后重试';
  }

  /// 知新服务的对话接口地址：`<服务地址>/v1/llm/responses`（ADR-0052）。
  static String responsesEndpoint(String base) => '$base/v1/llm/responses';

  /// 知新服务的嵌入接口地址：`<服务地址>/v1/llm`，嵌入客户端在它后面接
  /// `/embeddings`。
  static String embeddingsEndpoint(String base) => '$base/v1/llm';

  /// 给模型配置补上知新服务的对话地址与当前访问令牌；没有登录时返回 null。
  ///
  /// 保存的配置里只有模型名、上下文上限与图片开关，地址按
  /// [responsesEndpoint] 现拼，令牌不进 Keystore。没有登录或令牌取不到时返回
  /// null，让回答按未配置说明并给出登录入口；界面在设置页说明要先登录。
  Future<LlmConfig?> authorizeModelConfig(LlmConfig? stored) async {
    if (stored == null) return null;
    final epoch = _epoch;
    final target = await _hostedModelEndpoint();
    if (target == null || epoch != _epoch) return null;
    return stored.copyWith(
      endpoint: responsesEndpoint(target.base),
      apiKey: target.token,
      identityEpoch: epoch,
    );
  }

  /// 设置页的连接测试与保存前使用：把表单里的配置补上地址与令牌。
  Future<LlmConfig> prepareModelConfig(LlmConfig config) async {
    final authorized = await authorizeModelConfig(config);
    if (authorized == null) throw const AccountSignedOut();
    return authorized;
  }

  /// 语义索引选择知新服务时，每次嵌入请求前取服务地址与当前访问令牌。
  ///
  /// 令牌不进配置，过期或轮换之后下一次请求自然换新；没有登录或刷新失败时
  /// 抛 [EmbeddingSourceUnavailable]，索引更新据此停下本次剩余的请求。
  Future<EmbeddingEndpoint> embeddingEndpoint() async {
    final target = await _hostedModelEndpoint();
    if (target == null) {
      throw const EmbeddingSourceUnavailable('当前登录不可用，暂时无法使用知新服务的嵌入');
    }
    return (endpoint: embeddingsEndpoint(target.base), apiKey: target.token);
  }

  /// 一次取到服务地址与当前访问令牌；没有登录或令牌取不到时为 null。
  /// 两类地址由 [responsesEndpoint] 与 [embeddingsEndpoint] 在调用处各自拼出，
  /// 不在这里拼成同一个前缀。
  Future<({String base, String token})?> _hostedModelEndpoint() async {
    if (!networkAllowed) return null;
    final epoch = _epoch;
    final base = await serverBaseUrl();
    if (base.isEmpty || !networkAllowed) return null;
    final origin = ServerClient.originOf(base);
    final session = await _readSession();
    if (!networkAllowed ||
        epoch != _epoch ||
        session == null ||
        _sessionUnusable(session) ||
        session.serverOrigin != origin) {
      return null;
    }
    try {
      final current = await _fresh(session);
      // 刷新可能已经轮换并保存了令牌，但等待期间撤回联网同意后不能再交给模型。
      if (!networkAllowed ||
          epoch != _epoch ||
          _origin != origin ||
          current.serverOrigin != origin) {
        return null;
      }
      return (base: base, token: current.accessToken);
    } catch (_) {
      return null;
    }
  }

  Future<ModelUsage> modelUsage() =>
      _callForCurrentIdentity((client, token) => client.modelUsage(token));

  Future<TaskReceipt?> taskReceipt(String taskId) async {
    final usage = await _callForCurrentIdentity(
      (client, token) => client.modelUsage(token, taskId: taskId),
    );
    return usage.tasks.where((t) => t.id == taskId).firstOrNull;
  }

  Future<SpendingPolicy> saveSpendingPolicy(SpendingPolicy policy) =>
      _callForCurrentIdentity(
        (client, token) => client.saveSpendingPolicy(token, policy),
      );

  Future<ServerQuota> quota() =>
      call<ServerQuota>((client, token) => client.quota(token));

  Future<QuotaPurchaseOverview> quotaPurchases() async {
    try {
      return await _callForCurrentIdentity(
        (client, token) => client.quotaPurchases(token),
      );
    } on ServerProblem catch (error) {
      throw _purchaseFailure(error);
    }
  }

  /// 取托管购买页链接。商品不可售时服务端回 409，这里翻译成购买失败的种类，
  /// 由面板分别说明是已下架还是单位不对。
  ///
  /// [clientRequestNo] 是同一次点击的幂等键：同一个键重试复用同一张链接，换一次
  /// 点击换一个键；不传时服务端每次生成新链接（ADR-0074）。
  Future<QuotaPurchaseLink> quotaPurchaseLink({
    String? skuId,
    String? clientRequestNo,
  }) async {
    try {
      return await _callForCurrentIdentity(
        (client, token) => client.quotaPurchaseLink(
          token,
          skuId: skuId,
          clientRequestNo: clientRequestNo,
        ),
      );
    } on ServerProblem catch (error) {
      throw _purchaseFailure(error);
    }
  }

  Future<QuotaBalance> quotaBalance() async {
    try {
      return await _callForCurrentIdentity(
        (client, token) => client.quotaBalance(token),
      );
    } on ServerProblem catch (error) {
      throw _purchaseFailure(error);
    }
  }

  /// 把数据层的拒绝翻译成购买面板能分辨的失败种类；界面不直接依赖数据层。
  QuotaPurchaseFailure _purchaseFailure(ServerProblem error) {
    final kind = switch (error.code) {
      'rate_limited' => QuotaPurchaseFailureKind.rateLimited,
      'conflict' => QuotaPurchaseFailureKind.conflict,
      'contact_unverified' => QuotaPurchaseFailureKind.contactUnverified,
      'offline' => QuotaPurchaseFailureKind.offline,
      'unavailable' ||
      'upstream_failed' => QuotaPurchaseFailureKind.unavailable,
      _ when error.status == 403 => QuotaPurchaseFailureKind.contactUnverified,
      _ => QuotaPurchaseFailureKind.unknown,
    };
    final seconds = error.retryAfterSeconds;
    return QuotaPurchaseFailure(
      kind,
      retryAfter: seconds == null || seconds <= 0
          ? null
          : Duration(seconds: seconds),
    );
  }

  Future<List<ServerModel>> models() =>
      call<List<ServerModel>>((client, token) => client.models(token));

  /// 当前访问令牌的设备标识，用于同步基线的请求编号。
  Future<String> deviceId() => store.deviceId();

  /// 清掉偏好文件里的同步状态，并让同步服务把库里的推送位置改成不阻塞。
  ///
  /// 位置与 scope 保留在库里，由同步服务决定重新登录同一账号时是否继续用；
  /// 这里只负责通知，账号操作本身不依赖回调是否成功。
  Future<void> _clearSyncState() async {
    await syncPreferences.clearSyncState();
    final callback = onSyncStateCleared;
    if (callback == null) return;
    try {
      await callback();
    } catch (_) {
      // 同步位置的簿记失败不影响退出、删除与清除云端这些账号操作。
    }
  }

  void dispose() {
    _disposed = true;
    _advanceEpoch();
    unawaited(_syncChanges.close());
    _client?.dispose();
    _client = null;
  }

  /// 只列出同一服务实例的其他会话，页面无需接触它们的凭据。
  Future<List<SavedAccount>> savedAccounts() async {
    final epoch = _epoch;
    final origin = await serverOrigin();
    final all = await store.accounts();
    _ensureIdentityUnchanged(epoch);
    return [
      for (final account in all.others.values)
        if (account.session.serverOrigin == origin)
          (
            spaceId: account.spaceId,
            label: account.profile?.displayLabel ?? account.identifier,
            expired: _sessionUnusable(account.session),
          ),
    ];
  }

  Future<void> switchAccount(String spaceId) async {
    if (onSignedIn == null) throw const AccountConfigException('当前无法切换账号空间');
    await _activate(spaceId: spaceId);
  }

  /// 移除非当前账号的本机凭据。删除该账号的本机空间前也必须移除凭据。
  Future<void> forgetAccount(String spaceId) async {
    final epoch = _epoch;
    await _serializeIdentityWrite(() async {
      final all = await store.accounts();
      _ensureIdentityUnchanged(epoch);
      if (all.current?.spaceId == spaceId) {
        throw const AccountConfigException('请先退出当前账号');
      }
      if (all.others.remove(spaceId) != null) await store.writeAccounts(all);
    });
  }

  /// 登录或切换只提交一次安全存储写入。重新读取目标，避免使用列表加载时的旧令牌。
  Future<void> _activate({StoredAccount? account, String? spaceId}) async {
    if (_disposed || _activating) throw const AccountSignedOut();
    _activating = true;
    try {
      await _selectAccount(account, spaceId);
    } finally {
      _activating = false;
      _notifySyncChanges();
    }
  }

  Future<void> _selectAccount(StoredAccount? account, String? spaceId) async {
    _advanceEpoch();
    final epoch = _epoch;
    final origin = await serverOrigin();
    final (next, previous) = await _serializeIdentityWrite(() async {
      final all = await store.accounts();
      _ensureIdentityUnchanged(epoch);
      final next = account ?? all.others[spaceId];
      if (next == null ||
          next.session.serverOrigin != origin ||
          _sessionUnusable(next.session)) {
        throw const AccountConfigException('登录已失效，请重新登录');
      }
      final previous = all.current;
      all.activate(next);
      if (onSignedIn == null) all.others.clear();
      await store.writeAccounts(all);
      return (next, previous);
    });
    _ensureIdentityUnchanged(epoch);
    try {
      await onSignedIn?.call(
        next.session,
        next.profile,
        restoring: account == null,
      );
    } catch (_) {
      // 空间重建会关闭本服务。若打开失败，只撤回本次选择，不覆盖后来登录的账号。
      if (previous != null && previous.spaceId != next.spaceId) {
        await _serializeIdentityWrite(() async {
          final all = await store.accounts();
          final original = all.others[previous.spaceId];
          if (original != null &&
              all.current?.session.refreshToken == next.session.refreshToken) {
            all.activate(original);
            await store.writeAccounts(all);
          }
        });
      }
      rethrow;
    }
  }

  Future<AccountSnapshot> _adopt(ServerTokens tokens, String identifier) async {
    final epoch = _epoch;
    // 会话绑定到签发它的实例：来源在请求之前读好，网络往返期间切换实例时
    // 下面的代次检查会丢弃这次登录结果。
    final origin = await serverOrigin();
    // 登录响应不带登录方式列表，多读一次 /v1/me；读不到不影响这次登录，账号页
    // 下一次打开会再读。
    final profile = await _fetchProfile(
      tokens.accessToken,
      tokens.userId,
      origin,
    );
    _ensureIdentityUnchanged(epoch);
    final session = AccountSession(
      userId: tokens.userId,
      serverOrigin: origin,
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      accessExpiresAt: tokens.accessExpiresAt,
      refreshExpiresAt: tokens.refreshExpiresAt,
    );
    final account = StoredAccount(
      session,
      profile,
      identifier.trim().toLowerCase(),
    );
    final result = AccountSnapshot(
      serverBaseUrl: await serverBaseUrl(),
      session: session,
      profile: profile,
      autoSync: await autoSync(),
    );
    _ensureIdentityUnchanged(epoch);
    await _activate(account: account);
    if (onSignedIn != null) return result;
    final state = await syncPreferences.syncState();
    final identity = '${session.serverOrigin}|${session.userId}';
    final lastIdentity = await syncPreferences.lastIdentity();
    await syncPreferences.setLastIdentity(identity);
    final switched = lastIdentity.isNotEmpty && lastIdentity != identity;
    if (switched) {
      // 换了一个账号（或实例）：旧账号的同步位置不能用，自动同步先暂停，
      // 等用户在账号页确认之后再恢复。
      await _clearSyncState();
      await setAutoSync(false);
    } else if (state != null &&
        (state.userId != session.userId ||
            state.serverOrigin != session.serverOrigin)) {
      await _clearSyncState();
    }
    return AccountSnapshot(
      serverBaseUrl: await serverBaseUrl(),
      session: session,
      profile: profile,
      autoSync: await autoSync(),
      usesDefaultServer: await devicePreferences.usesDefaultServerBaseUrl(),
    );
  }

  /// 读一次账号资料；网络失败或服务端不可达时返回 null，登录本身照常完成。
  Future<AccountProfile?> _fetchProfile(
    String accessToken,
    String userId,
    String origin,
  ) async {
    try {
      final client = await _requireClient();
      final remote = await client.me(accessToken);
      if (remote.userId != userId) return null;
      return AccountProfile.fromServer(remote, serverOrigin: origin);
    } catch (_) {
      return null;
    }
  }

  /// 读本机的资料，只认与会话同一个账号、同一个实例的那一份。
  Future<AccountProfile?> _readProfile(AccountSession session) async {
    final profile = await store.readProfile(origin: session.serverOrigin);
    if (profile == null || profile.userId != session.userId) return null;
    return profile;
  }

  Future<AccountSession> _requireSession() async {
    final epoch = _epoch;
    final session = await _readSession();
    if (session == null) throw const AccountSignedOut();
    if (_sessionUnusable(session)) {
      await _expireSession(epoch);
      throw const AccountSignedOut();
    }
    return session;
  }

  /// 访问令牌在到期前一分钟就换新，避免请求发到一半过期。
  Future<AccountSession> _fresh(AccountSession session) {
    final remaining = session.accessExpiresAt.difference(_now());
    if (remaining > const Duration(minutes: 1)) return Future.value(session);
    return _refreshStale(session);
  }

  /// 按注入时钟判断会话是否还能用。
  ///
  /// 刷新令牌过期，或上一次刷新留下了请求标识但已经超出可重试窗口时，都按失效
  /// 处理：旧刷新令牌再发出去可能被服务端当成盗用，需要重新登录。
  bool _sessionUnusable(AccountSession session) => !session.usableAt(_now());

  /// 共享同一身份的刷新任务。
  ///
  /// 从读会话开始就按身份代次、服务实例与账号登记：同一个身份的并发调用只发出
  /// 一次逻辑刷新，晚到的调用直接等待已有任务，不会再读一次旧会话另起刷新。
  Future<AccountSession> _refreshStale(AccountSession stale) {
    final epoch = _epoch;
    final key = '$epoch|${stale.serverOrigin}|${stale.userId}';
    final pending = _refreshes[key];
    if (pending != null) return pending.future!;
    final flight = _RefreshFlight(key);
    _refreshes[key] = flight;
    final future = _refresh(stale, epoch, flight);
    flight.future = future;
    return future;
  }

  Future<AccountSession> _refresh(
    AccountSession stale,
    int epoch,
    _RefreshFlight flight,
  ) async {
    try {
      // 读会话也放在共享任务里：并发调用在第一次刷新结束之后才读到旧值，也不会
      // 再发起第二次刷新。
      final current = await _readSession();
      if (current == null ||
          current.serverOrigin != stale.serverOrigin ||
          current.userId != stale.userId) {
        throw const AccountSignedOut();
      }
      _ensureIdentityUnchanged(epoch);
      // 别的请求已经换过令牌时直接用它，不再拿旧刷新令牌去换。
      if (current.accessToken != stale.accessToken &&
          current.accessExpiresAt.difference(_now()) >
              const Duration(minutes: 1)) {
        return current;
      }
      final client = await _requireClient();
      _ensureIdentityUnchanged(epoch);
      if (ServerClient.originOf(client.baseUrl) != current.serverOrigin) {
        throw const AccountSignedOut();
      }
      final pending = await _prepareRefreshRequest(current, epoch);
      Duration? attemptTimeout() {
        final remaining =
            refreshRetryWindow - _now().difference(pending.startedAt);
        if (remaining <= Duration.zero) return Duration.zero;
        final capped = remaining < const Duration(seconds: 15)
            ? remaining
            : const Duration(seconds: 15);
        return client.timeout < capped ? client.timeout : capped;
      }

      Future<ServerTokens> attempt(Duration timeout) {
        _ensureIdentityUnchanged(epoch);
        _requireNetwork();
        return client.refresh(
          current.refreshToken,
          requestId: pending.requestId,
          timeout: timeout,
        );
      }

      ServerTokens tokens;
      try {
        final firstTimeout = attemptTimeout();
        if (firstTimeout == Duration.zero) {
          await _expireSession(epoch);
          throw const AccountSignedOut();
        }
        tokens = await attempt(firstTimeout!);
      } on ServerProblem catch (error) {
        if (error.isUnauthorized) rethrow;
        if (pending.created && _isNonRotatingRefreshError(error)) {
          await _clearPendingRefresh(epoch, current, pending.requestId);
          rethrow;
        }
        if (error.code != 'offline') rethrow;
        final retryTimeout = attemptTimeout();
        if (retryTimeout == Duration.zero) rethrow;
        // 轮换可能已经在服务端完成、只是响应没有回来；宽限期内换一组新令牌
        // 会被服务端当成盗用并撤销会话，所以只在窗口内按同一标识重试一次。
        tokens = await attempt(retryTimeout!);
      }
      // 刷新期间换了账号或实例：这次结果属于旧身份，不写回。
      _ensureIdentityUnchanged(epoch);
      final next = AccountSession(
        userId: current.userId,
        serverOrigin: current.serverOrigin,
        accessToken: tokens.accessToken,
        refreshToken: tokens.refreshToken,
        accessExpiresAt: tokens.accessExpiresAt,
        refreshExpiresAt: tokens.refreshExpiresAt,
      );
      await _saveSessionForEpoch(epoch, next);
      return next;
    } on ServerProblem catch (error) {
      if (error.isUnauthorized && epoch == _epoch) {
        await _expireSession(epoch);
        throw const AccountSignedOut();
      }
      rethrow;
    } finally {
      // 只清除自己的登记：旧任务结束时新身份可能已经登记了新的刷新任务。
      if (identical(_refreshes[flight.key], flight)) {
        _refreshes.remove(flight.key);
      }
    }
  }

  /// 确认本次失败没有在服务端轮换刷新令牌：请求尚未发出，或服务端在轮换前拒绝。
  ///
  /// 服务端提交轮换后，数据库回执或代理转发仍可能失败。任何 5xx 都不能证明
  /// 旧令牌尚未使用，窗口内重试必须保留原标识（ADR-0028）。
  static bool _isNonRotatingRefreshError(ServerProblem error) {
    if (error.status == 0) {
      return error.code == 'offline' && error.extra['unsent'] == true;
    }
    return const {400, 403, 429}.contains(error.status);
  }

  Future<void> _clearPendingRefresh(
    int epoch,
    AccountSession current,
    String requestId,
  ) async {
    if (_disposed || epoch != _epoch) return;
    final cleared = AccountSession(
      userId: current.userId,
      serverOrigin: current.serverOrigin,
      accessToken: current.accessToken,
      refreshToken: current.refreshToken,
      accessExpiresAt: current.accessExpiresAt,
      refreshExpiresAt: current.refreshExpiresAt,
    );
    try {
      await _serializeIdentityWrite(() async {
        if (_disposed || epoch != _epoch) return;
        final latest = await store.read(origin: current.serverOrigin);
        if (latest == null ||
            latest.userId != current.userId ||
            latest.refreshToken != current.refreshToken ||
            latest.refreshRequestId != requestId) {
          return;
        }
        await store.save(cleared);
      });
    } catch (_) {
      // 清除挂起标识失败不影响向调用方抛出原始网络或服务错误。
    }
  }

  /// 取本次刷新要用的请求标识。
  ///
  /// 会话里已经记着上一次刷新的标识与开始时间时：还在窗口内就复用，服务端据此
  /// 把重启后的重试当作同一次刷新；超出窗口或记录不完整就清掉会话要求重新登录。
  /// 没有记录时生成新标识，并在发出请求之前与旧令牌一起落盘。
  Future<({String requestId, DateTime startedAt, bool created})>
  _prepareRefreshRequest(AccountSession current, int epoch) async {
    final savedRequestId = current.refreshRequestId;
    final startedAt = current.refreshStartedAt;
    if (savedRequestId != null || startedAt != null) {
      if (savedRequestId == null ||
          startedAt == null ||
          _sessionUnusable(current)) {
        await _expireSession(epoch);
        throw const AccountSignedOut();
      }
      return (requestId: savedRequestId, startedAt: startedAt, created: false);
    }
    final requestId = newUuidV7();
    final now = _now();
    final pending = current.copyWith(
      refreshRequestId: requestId,
      refreshStartedAt: now,
    );
    await _saveSessionForEpoch(epoch, pending);
    return (requestId: requestId, startedAt: now, created: true);
  }

  // 各空间共用安全存储。旧服务销毁后已经发出的写入也必须先结束。
  static Completer<void>? _identityWrites;

  static Future<T> _serializeIdentityWrite<T>(
    Future<T> Function() action,
  ) async {
    final previous = _identityWrites;
    final done = _identityWrites = Completer<void>();
    try {
      if (previous != null) await previous.future;
      return await action();
    } finally {
      if (identical(_identityWrites, done)) _identityWrites = null;
      done.complete();
    }
  }

  /// 写入期间发起的切换或退出会在同一队列里读取最新凭据。这里不能删除
  /// 刚轮换的令牌，否则切回原账号时会丢失有效会话。
  Future<void> _saveSessionForEpoch(int epoch, AccountSession session) =>
      _serializeIdentityWrite(() async {
        _ensureIdentityUnchanged(epoch);
        await store.save(session);
        _ensureIdentityUnchanged(epoch);
      });

  Future<void> _expireSession(int epoch) async {
    if (_disposed || epoch != _epoch) return;
    if (!await _clearSession()) return;
    onSessionExpired?.call();
  }

  void _requireNetwork() {
    if (_disposed || !networkAllowed) {
      throw const AccountConfigException('请先阅读并同意用户须知与隐私政策');
    }
  }

  Future<ServerClient> _requireClient() async {
    _requireNetwork();
    final epoch = _epoch;
    final base = await serverBaseUrl();
    _ensureIdentityUnchanged(epoch);
    _requireNetwork();
    if (base.isEmpty) {
      throw const AccountConfigException('请在开发者模式页面中填写知新服务地址');
    }
    return _clientFor(base);
  }

  ServerClient _clientFor(String baseUrl) {
    final existing = _client;
    if (existing != null) return existing;
    final created = createClient(baseUrl);
    _client = created;
    return created;
  }
}

/// 一次进行中的逻辑刷新；登记在 [AccountService._refreshes] 里供同身份共享。
class _RefreshFlight {
  _RefreshFlight(this.key);

  final String key;
  Future<AccountSession>? future;
}

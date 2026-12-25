import 'dart:convert';

import '../../ai/llm_config.dart' show SecretStore;
import '../../domain/models/account_models.dart';
import '../../domain/rules/uuid_v7.dart';

/// 同一份安全存储记录中的登录凭据与资料。只向界面提供空间标识和显示名。
class StoredAccount {
  const StoredAccount(this.session, this.profile, this.identifier);

  final AccountSession session;
  final AccountProfile? profile;
  final String identifier;

  String get spaceId => session.spaceId;

  bool matches(String email) =>
      identifier == email ||
      (profile?.identities.any((i) => i.identifier.toLowerCase() == email) ??
          false);

  Map<String, Object?> toJson() => {
    ...session.toJson(),
    'identifier': identifier,
    if (profile != null) 'profile': profile!.toJson(),
  };

  static StoredAccount? parse(Map<String, Object?> data) {
    final session = AccountSession.fromJson(data);
    if (session.userId.isEmpty ||
        session.refreshToken.isEmpty ||
        session.serverOrigin.isEmpty) {
      return null;
    }
    final raw = data['profile'];
    final profile = raw is Map<String, Object?>
        ? AccountProfile.fromJson(raw)
        : null;
    return StoredAccount(
      session,
      profile != null &&
              profile.userId == session.userId &&
              profile.serverOrigin == session.serverOrigin &&
              profile.identities.isNotEmpty
          ? profile
          : null,
      data['identifier'] as String? ?? '',
    );
  }
}

/// 当前账号和其他账号一次写入，切换中断时不会留下两份可用的旧令牌。
/// 修改操作由 AccountService 跨空间串行执行。
class DeviceAccounts {
  DeviceAccounts({this.current});

  StoredAccount? current;
  final others = <String, StoredAccount>{};

  void activate(StoredAccount account) {
    final previous = current;
    if (previous != null) others[previous.spaceId] = previous;
    others.remove(account.spaceId);
    current = account;
  }
}

class AccountStore {
  AccountStore(this._secrets);

  static const String sessionKey = 'zhixin.account.session.v2';
  static const String profileKey = 'zhixin.account.profile.v1';
  static const String deviceIdKey = 'zhixin.account.device.v1';

  final SecretStore _secrets;

  /// 修改前必须读到完整名册。安全存储暂时不可用时，禁止用空名册覆盖。
  Future<DeviceAccounts> accounts() async {
    final raw = await _secrets.read(sessionKey);
    if (raw == null) return DeviceAccounts();
    final data = jsonDecode(raw) as Map<String, Object?>;
    if (!data.containsKey('others')) {
      final profile = await _secrets.read(profileKey);
      if (profile != null) data['profile'] = jsonDecode(profile);
    }
    final result = DeviceAccounts(current: StoredAccount.parse(data));
    for (final item in data['others'] as List? ?? const []) {
      final saved = StoredAccount.parse(item as Map<String, Object?>);
      if (saved != null && saved.spaceId != result.current?.spaceId) {
        result.others[saved.spaceId] = saved;
      }
    }
    return result;
  }

  Future<void> writeAccounts(DeviceAccounts accounts) async {
    if (accounts.current == null && accounts.others.isEmpty) {
      await _secrets.delete(sessionKey);
    } else {
      await _secrets.write(
        sessionKey,
        jsonEncode({
          ...?accounts.current?.toJson(),
          'others': accounts.others.values.map((a) => a.toJson()).toList(),
        }),
      );
    }
  }

  Future<StoredAccount?> _current(String? origin) async {
    try {
      final account = (await accounts()).current;
      if (origin != null && account?.session.serverOrigin != origin) {
        return null;
      }
      return account;
    } catch (_) {
      return null;
    }
  }

  Future<AccountSession?> read({String? origin}) async =>
      (await _current(origin))?.session;

  Future<AccountProfile?> readProfile({String? origin}) async =>
      (await _current(origin))?.profile;

  Future<void> save(AccountSession session) async {
    final all = await accounts();
    final previous = all.current;
    final same = previous?.spaceId == session.spaceId;
    all.activate(
      StoredAccount(
        session,
        same ? previous?.profile : null,
        same ? previous!.identifier : '',
      ),
    );
    await writeAccounts(all);
  }

  Future<void> saveProfile(AccountProfile profile) async {
    final all = await accounts();
    final active = all.current;
    if (active == null ||
        active.session.userId != profile.userId ||
        active.session.serverOrigin != profile.serverOrigin) {
      return;
    }
    all.current = StoredAccount(active.session, profile, active.identifier);
    await writeAccounts(all);
  }

  Future<void> clear() async {
    final all = await accounts();
    all.current = null;
    await _secrets.delete(profileKey);
    await writeAccounts(all);
  }

  Future<void> clearAll() async {
    await _secrets.delete(profileKey);
    await _secrets.delete(sessionKey);
  }

  /// 本机设备标识；第一次调用时生成并保存，之后一直复用。
  Future<String> deviceId() async {
    final existing = await _secrets.read(deviceIdKey);
    if (existing != null && existing.trim().isNotEmpty) return existing.trim();
    final created = newUuidV7();
    await _secrets.write(deviceIdKey, created);
    return created;
  }
}

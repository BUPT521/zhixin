import 'package:path/path.dart' as p;

import '../atomic_file.dart';

/// 同步状态所属的账号与服务实例；换账号或换实例时据此清掉不属于当前身份的旧状态。
///
/// 同步位置与世代随库保存在当前空间的 `revision_cursor` 表里，这里只记录状态
/// 属于哪个账号与实例（ADR-0056）。旧版本写下的同步时间、摘要比对与旧协议标记
/// 已经不再保留，读回时忽略。
class SyncState {
  const SyncState({required this.userId, required this.serverOrigin});

  factory SyncState.fromJson(Map<String, Object?> json) => SyncState(
    userId: json['user_id'] as String? ?? '',
    serverOrigin: json['server_origin'] as String? ?? '',
  );

  final String userId;

  /// 游标所属服务实例的来源（协议、主机与端口）。
  final String serverOrigin;

  Map<String, Object?> toJson() => {
    'user_id': userId,
    'server_origin': serverOrigin,
  };
}

/// 账号同步偏好：自动同步开关、上次登录身份与同步状态。
///
/// 这几项跟着本机空间走：换账号空间之后读的是另一份，文件放在空间目录里，
/// 与设备级的服务地址偏好 [DevicePreferencesStore] 用两个不同的文件名。写成
/// 先写临时文件再改名，界面切换自动同步与同步收尾写状态可能同时发生，两个
/// 动作各自在这份文件上读改写，改的口径见 [AtomicJsonFile]。
class SyncPreferencesStore {
  SyncPreferencesStore({required this.filesDir});

  static const String fileName = 'sync.json';

  final String filesDir;

  String get path => p.join(filesDir, fileName);

  AtomicJsonFile get _file => AtomicJsonFile(path);

  Future<Map<String, Object?>> _read() => _file.read();

  /// 读最新的内容、改一个键再整体写回，这一段在这份文件的队列里独占执行。
  Future<void> _mutate(void Function(Map<String, Object?> raw) change) =>
      _file.update(change);

  Future<bool> autoSync() async {
    final raw = await _read();
    return raw['auto_sync'] != false;
  }

  Future<void> setAutoSync(bool value) => _mutate((raw) {
    raw['auto_sync'] = value;
  });

  /// 上一次登录的身份（实例来源与账号）；用它判断这次登录是不是换了账号，
  /// 换了账号就把自动同步先停下来，等用户确认之后再恢复。
  Future<String> lastIdentity() async {
    final raw = await _read();
    final value = raw['last_identity'];
    return value is String ? value.trim() : '';
  }

  Future<void> setLastIdentity(String value) => _mutate((raw) {
    raw['last_identity'] = value.trim();
  });

  Future<SyncState?> syncState() async {
    final raw = await _read();
    final state = raw['sync_state'];
    if (state is! Map) return null;
    final decoded = SyncState.fromJson(state.cast<String, Object?>());
    return decoded.userId.isEmpty || decoded.serverOrigin.isEmpty
        ? null
        : decoded;
  }

  Future<void> saveSyncState(SyncState state) => _mutate((raw) {
    raw['sync_state'] = state.toJson();
  });

  Future<void> clearSyncState() => _mutate((raw) {
    raw.remove('sync_state');
  });
}

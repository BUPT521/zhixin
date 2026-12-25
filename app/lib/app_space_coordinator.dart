import 'app_composition.dart';
import 'application/account_service.dart'
    show AccountConfigException, AccountSignedOut;
import 'domain/models/server_models.dart' show ServerProblem;
import 'platform/app_paths.dart';

/// 空间切换与清空：换库、删掉当前空间、清空本机学习数据与云端数据。
class AppSpaceCoordinator {
  AppSpaceCoordinator(this._composition);

  final AppComposition _composition;

  bool get managesSpaces => _composition.managesSpaces;
  String get spaceId => _composition.spaceId;
  AppSpaces? get spaces => _composition.spaces;
  AppPaths get devicePaths => _composition.devicePaths;

  Future<void> changeSpace(
    String id, {
    bool adoptLocal = false,
    bool deleteCurrent = false,
    String? label,
  }) async => _composition.changeSpace?.call(
    id,
    adoptLocal: adoptLocal,
    deleteCurrent: deleteCurrent,
    label: label,
  );

  Future<void> clearAllData({required String password}) async {
    final sync = _composition.sync!;
    await sync.withSyncPaused(() async {
      final account = _composition.account;
      final autoSync = await account.autoSync();
      if (autoSync) await account.setAutoSync(false);
      try {
        await account.clearCloudData(password: password);
      } on AccountSignedOut {
        if (autoSync) await account.setAutoSync(true);
        rethrow;
      } on AccountConfigException {
        if (autoSync) await account.setAutoSync(true);
        rethrow;
      } on ServerProblem catch (error) {
        if (autoSync && _definitelyNotCleared(error)) {
          await account.setAutoSync(true);
        }
        rethrow;
      }
      if (managesSpaces) {
        await changeSpace(spaceId, deleteCurrent: true);
      } else {
        await _composition.resetAllData();
        await sync.clearState(forgetPosition: true);
      }
    });
  }

  /// 只有在云端清除请求明确没有被执行时才恢复自动同步偏好；
  /// 断网、超时、409 进行中或 5xx 等结果未知情形继续保持暂停，避免旧待推数据覆盖已清空的云端。
  static bool _definitelyNotCleared(ServerProblem error) =>
      error.code == 'invalid_credentials' ||
      error.code == 'unauthorized' ||
      error.code == 'invalid_code' ||
      error.code == 'invalid_request' ||
      error.code == 'contact_unverified' ||
      error.code == 'rate_limited' ||
      error.code == 'redirect_blocked' ||
      error.code == 'not_implemented' ||
      (error.status >= 400 && error.status < 500 && !error.isConflict);

  Future<void> deleteLocalSpace(String id) async {
    if (id == spaceId) {
      await changeSpace(id, deleteCurrent: true);
    } else {
      await _composition.account.forgetAccount(id);
      await spaces!.delete(id);
    }
  }

  Future<void> closeSpace() => _composition.close();
  bool get closing => _composition.closing;
}

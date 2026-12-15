import 'app_composition.dart';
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
      } on ServerProblem catch (error) {
        if (autoSync && error.code == 'invalid_credentials') {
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

  Future<void> deleteLocalSpace(String id) async {
    if (id == spaceId) {
      await changeSpace(id, deleteCurrent: true);
    } else {
      await spaces!.delete(id);
    }
  }

  Future<void> closeSpace() => _composition.close();
  bool get closing => _composition.closing;
}

import 'dart:async';

import '../data/cloud/server_client.dart';
import '../domain/models/server_models.dart';
import 'account_service.dart';
import 'sync_service.dart';

/// 每个前台账号空间最多订阅一次。登录状态、服务实例或自动同步偏好改变时
/// 立即撤销旧连接和重连计时器，重新核对资格。
class SyncEventWatcher {
  SyncEventWatcher(this.sync) {
    _settings = sync.account.syncSettingsChanges.listen(
      (_) => _restart(),
      onDone: dispose,
    );
  }

  final SyncService sync;
  late final StreamSubscription<void> _settings;
  RequestCancelToken? _connection;
  Timer? _retry;
  RequestCancelToken? _stream;
  bool get connected => _stream != null && !_stream!.isCancelled;
  bool _active = false;
  bool _disposed = false;
  int _failures = 0;

  void setActive(bool active) {
    if (_disposed || active == _active) return;
    _active = active;
    _restart();
  }

  void _restart() {
    _connection?.cancel();
    _retry?.cancel();
    _failures = 0;
    if (_active && !_disposed) unawaited(_connect());
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _restart();
    unawaited(_settings.cancel());
  }

  Future<void> _connect() async {
    final account = sync.account;
    final epoch = account.identityEpoch;
    final cancel = _connection = RequestCancelToken();
    bool current() =>
        !cancel.isCancelled &&
        !account.disposed &&
        account.networkAllowed &&
        epoch == account.identityEpoch;
    int? retryAfter;
    var received = false;
    try {
      if (!current()) return;
      final user = await account.snapshot();
      if (!current() || !user.signedIn || !user.autoSync) return;
      await account.call((client, token) async {
        if (!current()) return;
        await for (final event in client.syncEvents(
          token,
          cancelToken: cancel,
        )) {
          if (!current()) return;
          _stream = cancel;
          received = true;
          await sync.onCloudChange(
            generation: event.generation,
            head: event.head,
          );
        }
      });
    } on AccountSignedOut {
      return;
    } on ServerProblem catch (error) {
      if (error.isCancelled) return;
      retryAfter = error.retryAfterSeconds;
      if (error.status >= 400 && error.status < 500 && error.status != 429) {
        retryAfter ??= 30;
      }
    } catch (_) {
      // 通知失败不改变同步成功时间和界面状态。重连时会收到最新世代与游标。
    } finally {
      // 发送请求等待响应头超时也须中止底层连接。
      cancel.cancel();
    }
    if (!_active ||
        _disposed ||
        !identical(cancel, _connection) ||
        account.disposed ||
        !account.networkAllowed ||
        epoch != account.identityEpoch) {
      return;
    }
    // 无通知能力的代理、断网和连接中断均由原来的增量拉取兜底。
    if (!received) {
      await sync.refreshIfStale();
      if (!_active || _disposed || !identical(cancel, _connection)) return;
    } else {
      _failures = 0;
    }
    final seconds = (retryAfter ?? 1 << _failures).clamp(1, 300);
    if (_failures < 5) _failures++;
    _retry = Timer(Duration(seconds: seconds), _connect);
  }
}

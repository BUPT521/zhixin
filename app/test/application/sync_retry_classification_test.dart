import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/domain/models/server_models.dart';

void main() {
  test('自动同步只重试断网、超时、限流与服务端错误', () {
    for (final status in [0, 408, 429, 500, 503]) {
      expect(
        SyncService.isTransientFailure(
          ServerProblem(code: 'transient', status: status),
        ),
        isTrue,
        reason: 'status $status 应当有限重试',
      );
    }
    for (final status in [400, 401, 403, 404, 409, 422]) {
      expect(
        SyncService.isTransientFailure(
          ServerProblem(code: 'final', status: status),
        ),
        isFalse,
        reason: 'status $status 要先处理，不在后台反复重试',
      );
    }
    expect(SyncService.isTransientFailure(StateError('x')), isFalse);
    expect(
      SyncService.isTransientFailure(const SyncGenerationChanged()),
      isFalse,
    );
  });
}

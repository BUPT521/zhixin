import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/domain/models/server_models.dart';

void main() {
  test('每日传输额度不足时显示方向和等待时间，停止自动重试', () {
    for (final direction in {'upload': '上传', 'download': '下载'}.entries) {
      final error = ServerProblem(
        code: 'rate_limited',
        status: 429,
        extra: {'reason': 'transfer_daily_limit', 'resource': direction.key},
        retryAfterSeconds: 7200,
      );
      expect(error.userMessage, contains(direction.value));
      expect(error.userMessage, contains('2 小时'));
      expect(SyncService.isTransientFailure(error), isFalse);
    }
  });

  test('只有同步原件未就绪的冲突可以自动补传', () {
    for (final reason in [
      'attachment_not_ready',
      'baseline_changed',
      'generation_mismatch',
    ]) {
      final error = ServerProblem(
        code: 'conflict',
        status: 409,
        extra: {'resource': 'sync', 'reason': reason},
      );
      expect(error.isGenerationMismatch, reason == 'generation_mismatch');
      expect(
        SyncService.isTransientFailure(error),
        reason == 'attachment_not_ready',
      );
    }
  });

  test('自动同步重试断网、超时、限流与服务端错误', () {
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

  test('世代变化按原因给出不同说明', () {
    final messages = {
      for (final cause in SyncGenerationCause.values)
        cause: SyncGenerationChanged(cause).toString(),
    };
    expect(
      messages.values.toSet(),
      hasLength(SyncGenerationCause.values.length),
      reason: '四种原因不能共用同一句提示',
    );
    expect(messages[SyncGenerationCause.resetRequired], contains('云端已重建'));
    expect(messages[SyncGenerationCause.generationMismatch], contains('世代已变化'));
    expect(messages[SyncGenerationCause.cursorBeyondHead], contains('超过云端记录'));
    expect(
      messages[SyncGenerationCause.cloudRowsOnFreshInstall],
      contains('都有数据'),
    );
  });
}

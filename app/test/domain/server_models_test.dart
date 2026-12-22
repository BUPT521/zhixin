import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/server_models.dart';

/// 服务端返回值的读法：同步世代的 409、账号显示行与令牌过期时间。
void main() {
  test('同步世代不一致的 409 要求先拉取对齐', () {
    const mismatch = ServerProblem(
      code: 'conflict',
      status: 409,
      extra: {'generation': 7},
    );
    expect(mismatch.isConflict, isTrue);
    expect(mismatch.isGenerationMismatch, isTrue);
    expect(mismatch.isLegacyBaseline, isFalse);
    expect(mismatch.serverGeneration, 7);

    const causedByReason = ServerProblem(
      code: 'conflict',
      status: 409,
      extra: {'reason': 'generation_mismatch'},
    );
    expect(causedByReason.isGenerationMismatch, isTrue);

    const conflictOnly = ServerProblem(code: 'conflict', status: 409);
    expect(conflictOnly.isGenerationMismatch, isTrue, reason: '冲突码本身就要先同步');
    expect(conflictOnly.serverGeneration, 0, reason: '没有世代字段时按 0');

    const baseline = ServerProblem(
      code: 'conflict',
      status: 409,
      extra: {'reason': 'legacy_baseline'},
    );
    expect(baseline.isLegacyBaseline, isTrue, reason: '重基线冲突要先于世代判断处理');

    const notConflict = ServerProblem(code: 'conflict', status: 500);
    expect(
      notConflict.isGenerationMismatch,
      isFalse,
      reason: '状态不是 409 时不算世代冲突',
    );
  });

  test('未实现的操作给一句笼统的说明，细节只留在开发者可见的文本里', () {
    const problem = ServerProblem(
      code: 'not_implemented',
      status: 501,
      detail: 'POST /v2/foo',
    );
    expect(problem.userMessage, '服务端还没有实现这个操作');
    expect(
      problem.toString(),
      'ServerProblem(501 not_implemented): POST /v2/foo',
    );
  });

  test('账号的显示行优先取已确认的登录方式，其次第一条，空名单给空串', () {
    const verified = ServerAccount(
      userId: 'user-1',
      identities: [
        ServerIdentity(
          id: 'identity-1',
          kind: 'email',
          identifier: 'a@example.com',
        ),
        ServerIdentity(
          id: 'identity-2',
          kind: 'phone',
          identifier: '13800000000',
          verified: true,
        ),
      ],
    );
    expect(verified.contactVerified, isTrue);
    expect(verified.displayLabel, '13800000000');

    const unverified = ServerAccount(
      userId: 'user-1',
      identities: [
        ServerIdentity(
          id: 'identity-1',
          kind: 'email',
          identifier: 'a@example.com',
        ),
        ServerIdentity(id: 'identity-2', kind: 'wechat', identifier: 'wx-id'),
      ],
    );
    expect(unverified.contactVerified, isFalse);
    expect(unverified.displayLabel, 'a@example.com', reason: '都未确认时取第一条');

    const empty = ServerAccount(userId: 'user-1');
    expect(empty.identities, isEmpty);
    expect(empty.contactVerified, isFalse);
    expect(empty.displayLabel, '');
  });

  test('令牌缺过期时间时访问令牌按当前、刷新令牌按三十天兜底', () {
    final before = DateTime.now();
    final tokens = ServerTokens.fromJson({
      'user_id': 'user-1',
      'access_token': 'access-1',
      'refresh_token': 'refresh-1',
    });

    expect(tokens.userId, 'user-1');
    expect(tokens.accessToken, 'access-1');
    expect(tokens.refreshToken, 'refresh-1');
    expect(tokens.accessExpiresAt.isBefore(before), isFalse);
    expect(
      tokens.refreshExpiresAt.isAfter(
        tokens.accessExpiresAt.add(const Duration(days: 29)),
      ),
      isTrue,
    );
  });

  test('令牌过期时间按服务端给的时刻解析成本地时间', () {
    final tokens = ServerTokens.fromJson({
      'user_id': 'user-1',
      'access_token': 'access-1',
      'refresh_token': 'refresh-1',
      'access_expires_at': '2026-12-22T10:00:00Z',
      'refresh_expires_at': '2027-01-21T10:00:00Z',
    });

    expect(
      tokens.accessExpiresAt.isAtSameMomentAs(DateTime.utc(2026, 12, 22, 10)),
      isTrue,
    );
    expect(tokens.accessExpiresAt.isUtc, isFalse, reason: '读回来的时刻换成设备本地时区');
    expect(
      tokens.refreshExpiresAt.isAtSameMomentAs(DateTime.utc(2027, 1, 21, 10)),
      isTrue,
    );
  });
}

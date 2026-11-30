import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/memory_tidy_service.dart';
import 'package:zhixin/application/memory_usage_service.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

final _now = DateTime(2026, 12, 1, 10);

MemoryRepository _repo(TestRig rig, DateTime at) =>
    MemoryRepository(rig.db, clock: () => at);

Future<String> _create(
  TestRig rig, {
  required String id,
  required String content,
  MemoryKind kind = MemoryKind.episodic,
  String? scope,
  DateTime? createdAt,
  DateTime? validUntil,
}) => _repo(rig, createdAt ?? DateTime(2026, 1, 1)).create(
  id: id,
  kind: kind,
  content: content,
  scope: scope,
  validUntil: validUntil,
);

MemoryTidyService _service(
  TestRig rig, {
  required DateTime statsStartedAt,
  Map<String, MemoryUsage> usage = const {},
}) => MemoryTidyService(
  memories: MemoryRepository(rig.db),
  transactions: WriteTransactions(rig.db, revisions: rig.engine),
  runtime: testRuntime(policy: () => TimePolicy(clock: () => _now)),
  statsStartedAtSource: () async => statsStartedAt,
  usageTotalsSource: () async => usage,
  idleDays: 60,
  protectionDays: 7,
);

void main() {
  test('只提出很久没用到、非常驻且过了保护期的条目', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    await _create(rig, id: 'stale', content: '很久以前的一道题');
    await _create(
      rig,
      id: 'resident',
      content: '只能上午学习',
      kind: MemoryKind.semantic,
    );
    await _create(
      rig,
      id: 'fresh',
      content: '刚写下的情景',
      createdAt: _now.subtract(const Duration(days: 1)),
    );
    await _create(rig, id: 'used', content: '上周还用过的情景');

    final suggestions = await _service(
      rig,
      statsStartedAt: DateTime(2026, 1, 1),
      usage: {
        'used': MemoryUsage(
          memoryId: 'used',
          deviceId: 'device-1',
          recallCount: 3,
          searchCount: 0,
          updatedAt: _now,
          lastRecalledAt: _now.subtract(const Duration(days: 5)),
        ),
      },
    ).suggestions();

    expect(suggestions.map((entry) => entry.memory.id), ['stale']);
    expect(suggestions.single.basis, contains('天没有进入回答'));
  });

  test('没有统计起点时不提出，避免新设备把所有记忆都报成没用过', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    await _create(rig, id: 'stale', content: '很久以前的一道题');
    final service = MemoryTidyService(
      memories: MemoryRepository(rig.db),
      transactions: WriteTransactions(rig.db, revisions: rig.engine),
      runtime: testRuntime(policy: () => TimePolicy(clock: () => _now)),
      statsStartedAtSource: () async => null,
    );
    expect(await service.suggestions(), isEmpty);
  });

  test('保留写 reviewed_at，计时从确认时间重新开始', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final id = await _create(rig, id: 'stale', content: '很久以前的一道题');
    final service = _service(rig, statsStartedAt: DateTime(2026, 1, 1));
    final suggestion = (await service.suggestions()).single;

    final result = await service.keep(suggestion);
    expect(result.changed, isTrue);
    final memory = await MemoryRepository(rig.db).byId(id);
    expect(memory!.reviewedAt, isNotNull);
    expect(await service.suggestions(), isEmpty);

    final undone = await rig.revisions.undoCommit(result.commitId!);
    expect(undone.applied, isTrue, reason: undone.message);
    expect((await MemoryRepository(rig.db).byId(id))!.reviewedAt, isNull);
  });

  test('打开页面之后记忆被改过，接受时跳过并说明', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final id = await _create(rig, id: 'stale', content: '很久以前的一道题');
    final service = _service(rig, statsStartedAt: DateTime(2026, 1, 1));
    final suggestion = (await service.suggestions()).single;

    await _repo(
      rig,
      _now,
    ).updateContent(id, content: '另一台设备改过的内容', kind: MemoryKind.episodic);
    final kept = await service.keep(suggestion);
    expect(kept.changed, isFalse);
    expect(kept.skippedReason, contains('已经改过'));
    expect((await MemoryRepository(rig.db).byId(id))!.reviewedAt, isNull);
  });

  test('设置有效期与删除各形成一条提交，撤销后恢复', () async {
    final rig = await openTestRigWithUndoRules();
    addTearDown(rig.close);
    final id = await _create(rig, id: 'stale', content: '很久以前的一道题');
    final service = _service(rig, statsStartedAt: DateTime(2026, 1, 1));
    final suggestion = (await service.suggestions()).single;

    final expired = await service.expire(suggestion, DateTime(2027, 1, 1));
    expect(expired.changed, isTrue);
    final memory = await MemoryRepository(rig.db).byId(id);
    expect(memory!.validUntil, DateTime(2027, 1, 1));

    final undone = await rig.revisions.undoCommit(expired.commitId!);
    expect(undone.applied, isTrue, reason: undone.message);
    expect((await MemoryRepository(rig.db).byId(id))!.validUntil, isNull);

    // 撤销会写回维护列，重新取一次建议再删除。
    final again = (await service.suggestions()).single;
    final deleted = await service.delete(again);
    expect(deleted.changed, isTrue);
    expect(
      (await MemoryRepository(rig.db).byId(id))!.status,
      MemoryStatus.deleted,
    );
  });
}

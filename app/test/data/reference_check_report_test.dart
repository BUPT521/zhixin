import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/backup/reference_check.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/reference_report.dart';

import '../support/test_db.dart';

/// 引用检查只收集问题、不拒绝整包（清单 B11、B23）：外键缺失与 `link` 两端
/// 查不到行才记一条，循环关联、未知表与没有 `id` 列的辅助表都不算问题。
/// 问题超过报告上限时只列前 [ReferenceReport.maxListedIssues] 处，总数照常。
void main() {
  late RawDatabase db;

  setUp(() async {
    db = await openTestDb();
  });

  tearDown(() => db.close());

  test('外键问题超过报告上限时只列前 50 处，总数照常', () async {
    const orphanCount = 55;
    // 拉取追平时外键检查是关着的，造数据时也关掉，才能留下外键缺失的行。
    await db.withoutForeignKeys(() async {
      for (var index = 0; index < orphanCount; index++) {
        await insertRow(db, 'attempt', {
          'id': 'attempt-missing-$index',
          'question_id': 'question-missing',
          'created_at': '2026-12-20 09:00:00',
          'updated_at': '2026-12-20 09:00:00',
        });
      }
    });

    final report = await checkReferences(db);
    expect(report.total, orphanCount);
    expect(report.issues, hasLength(ReferenceReport.maxListedIssues));
    expect(report.truncated, isTrue);
    expect(report.count, orphanCount);
    expect(report.summary, contains('发现 55 处引用问题'));
    expect(report.summary, contains('仅列出前 50 处'));
    expect(report.issues.map((issue) => issue.kind).toSet(), {
      ReferenceIssueKind.foreignKey,
    });
    expect(report.issues.map((issue) => issue.table).toSet(), {'attempt'});
    expect(
      report.issues.map((issue) => issue.id).toSet(),
      hasLength(ReferenceReport.maxListedIssues),
    );
  });

  test('两端都存在的循环关联不算问题，软删除的悬空关联也不查', () async {
    for (final id in ['mat-1', 'mat-2']) {
      await insertRow(db, 'material', {
        'id': id,
        'title': id,
        'source_kind': 'pdf',
        'created_at': '2026-12-20 09:00:00',
        'updated_at': '2026-12-20 09:00:00',
      });
    }
    await insertRow(db, 'link', {
      'id': 'link-a-to-b',
      'kind': 'about',
      'source_table': 'material',
      'source_id': 'mat-1',
      'target_table': 'material',
      'target_id': 'mat-2',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    await insertRow(db, 'link', {
      'id': 'link-b-to-a',
      'kind': 'about',
      'source_table': 'material',
      'source_id': 'mat-2',
      'target_table': 'material',
      'target_id': 'mat-1',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    await insertRow(db, 'link', {
      'id': 'link-deleted',
      'kind': 'about',
      'source_table': 'material',
      'source_id': 'mat-1',
      'target_table': 'material',
      'target_id': 'mat-deleted',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
      'deleted_at': '2026-12-21 09:00:00',
    });

    final report = await checkReferences(db);
    expect(report.isEmpty, isTrue);
    expect(report.truncated, isFalse);
    expect(report.summary, '未发现引用问题');
  });

  test('关联指向未知表或没有 id 列的辅助表时整端忽略', () async {
    await insertRow(db, 'link', {
      'id': 'link-unknown',
      'kind': 'about',
      'source_table': 'question',
      'source_id': 'question-missing',
      'target_table': 'app_meta',
      'target_id': 'not-a-row',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });
    await insertRow(db, 'link', {
      'id': 'link-foreign-table',
      'kind': 'about',
      'source_table': 'rev_stage_demo',
      'source_id': 'row-1',
      'target_table': 'material',
      'target_id': 'mat-missing',
      'created_at': '2026-12-20 09:00:00',
      'updated_at': '2026-12-20 09:00:00',
    });

    final report = await checkReferences(db);
    // 未知表整端忽略；`app_meta` 是本机辅助表但没有 `id` 列，同样没有主键可核对。
    expect(report.issues.map((issue) => issue.id), [
      'link-unknown',
      'link-foreign-table',
    ]);
    expect(report.issues.map((issue) => issue.detail), [
      'source 端 question/question-missing 不存在',
      'target 端 material/mat-missing 不存在',
    ]);
    expect(report.total, 2);
    expect(report.truncated, isFalse);
  });
}

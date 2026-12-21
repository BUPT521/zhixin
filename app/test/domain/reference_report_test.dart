import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/reference_report.dart';

/// 引用报告只是清单里的说明字段：缺省、写坏与未知键都不能让恢复失败，
/// 这里固定读取与展示的规则（清单 B23）。
void main() {
  test('报告按值往返，总数与截断状态保留', () {
    const report = ReferenceReport(
      issues: [
        ReferenceIssue(
          kind: ReferenceIssueKind.foreignKey,
          table: 'attempt',
          id: 'attempt-1',
          detail: '外键引用的记录不存在',
        ),
        ReferenceIssue(
          kind: ReferenceIssueKind.link,
          table: 'link',
          id: 'link-1',
          detail: 'source 端 question/q-1 不存在',
        ),
      ],
      total: 3,
      truncated: true,
    );
    final decoded = ReferenceReport.fromJson(report.toJson());
    expect(decoded.count, 3);
    expect(decoded.truncated, isTrue);
    expect(decoded.issues, hasLength(2));
    expect(
      decoded.issues.map((issue) => issue.describe),
      containsAll([
        contains('外键：attempt/attempt-1'),
        contains('关联：link/link-1'),
      ]),
    );
    expect(decoded.toJson(), report.toJson());
  });

  test('缺字段、写坏与未知键都按空报告读取，不抛异常', () {
    expect(ReferenceReport.fromJson(null).isEmpty, isTrue);
    expect(ReferenceReport.fromJson('oops').isEmpty, isTrue);
    expect(ReferenceReport.fromJson({'issues': 'oops'}).isEmpty, isTrue);
    final partial = ReferenceReport.fromJson({
      'issues': [
        {'table': 'link'},
        {'table': 'link', 'id': 'l-1', 'detail': 'target 端 tag/t-1 不存在'},
        {'kind': 'unknown_kind', 'table': 'link', 'id': 'l-2', 'detail': 'x'},
      ],
      'unknown': true,
    });
    expect(partial.issues, hasLength(2), reason: '字段不全的那条跳过');
    expect(partial.count, 2);
    expect(partial.issues.first.kind, ReferenceIssueKind.link);
    expect(
      partial.issues.last.kind,
      ReferenceIssueKind.link,
      reason: '未知类别按关联兜底',
    );

    // 只记了总数、没列明细的报告照样能读并说明数量。
    final countsOnly = ReferenceReport.fromJson({'issues': [], 'total': 5});
    expect(countsOnly.count, 5);
    expect(countsOnly.truncated, isTrue);
    expect(countsOnly.summary, contains('明细未列出'));
  });

  test('说明按类别计数，截断时注明只列出前几处', () {
    expect(ReferenceReport.empty.summary, '未发现引用问题');
    const listed = ReferenceReport(
      issues: [
        ReferenceIssue(
          kind: ReferenceIssueKind.foreignKey,
          table: 'message',
          id: 'm-1',
          detail: '外键引用的记录不存在',
        ),
      ],
      total: 12,
      truncated: true,
    );
    expect(listed.summary, contains('12 处'));
    expect(listed.summary, contains('外键 1 处'));
    expect(listed.summary, contains('关联 0 处'));
    expect(listed.summary, contains('仅列出前 1 处'));
    expect(listed.briefLines(limit: 3).single, contains('message/m-1'));
  });
}

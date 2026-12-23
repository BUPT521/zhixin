import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/reference_report.dart';

/// 清单必须提供完整的引用报告，报告列出的悬空引用只供说明。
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

  test('引用报告必须提供明细、总数和截断状态，明细必须声明问题类别', () {
    final empty = ReferenceReport.empty.toJson();
    const issue = {
      'kind': 'link',
      'table': 'link',
      'id': 'l-1',
      'detail': 'target 端 tag/t-1 不存在',
    };
    for (final invalid in [
      null,
      'oops',
      for (final key in empty.keys) {...empty}..remove(key),
      {...empty, 'issues': 'oops'},
      {...empty, 'total': 5},
      {...empty, 'truncated': true},
      for (final malformed in [
        for (final key in issue.keys) {...issue}..remove(key),
        {...issue, 'kind': 'unknown'},
      ])
        {
          ...empty,
          'total': 1,
          'issues': [malformed],
        },
    ]) {
      expect(() => ReferenceReport.fromJson(invalid), throwsFormatException);
    }
    final countsOnly = ReferenceReport.fromJson({
      ...empty,
      'total': 5,
      'truncated': true,
    });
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

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/study.dart';

/// 学习库的记录模型：标签顺序、材料派生与待办状态。
void main() {
  test('标签的 name 取 title，删除后不再是活动标签', () {
    const tag = Tag(
      id: 'tag-1',
      title: '线性代数',
      targetDate: '2026-12-31',
      isPinned: true,
    );
    expect(tag.name, '线性代数');
    expect(tag.active, isTrue);
    expect(tag.deleted, isFalse);

    final removed = Tag(
      id: 'tag-1',
      title: '线性代数',
      deletedAt: DateTime.utc(2026, 12, 22),
    );
    expect(removed.active, isFalse);
    expect(removed.deleted, isTrue);
  });

  test('改标签名称与常用状态保留标识，清空截止日期要显式说明', () {
    final createdAt = DateTime.utc(2026, 12, 1);
    final tag = Tag(
      id: 'tag-1',
      title: '线性代数',
      targetDate: '2026-12-31',
      createdAt: createdAt,
    );

    final renamed = tag.copyWith(title: '高等代数', isPinned: true);
    expect(renamed.id, 'tag-1');
    expect(renamed.title, '高等代数');
    expect(renamed.isPinned, isTrue);
    expect(renamed.targetDate, '2026-12-31', reason: '没提截止日期就保留');
    expect(renamed.createdAt, createdAt);

    expect(tag.copyWith(targetDate: '2027-01-10').targetDate, '2027-01-10');
    expect(tag.copyWith(clearTargetDate: true).targetDate, isNull);
  });

  test('标签顺序：常用在前，同组按名称升序，同名的按标识稳定', () {
    final input = [
      const Tag(id: 'tag-4', title: 'Beta'),
      const Tag(id: 'tag-1', title: 'Beta', isPinned: true),
      const Tag(id: 'tag-3', title: 'Alpha'),
      const Tag(id: 'tag-2', title: 'Alpha', isPinned: true),
      const Tag(id: 'tag-5', title: 'Alpha', isPinned: true),
    ];

    final ordered = orderedTags(input);
    expect(ordered.map((tag) => tag.id), [
      'tag-2',
      'tag-5',
      'tag-1',
      'tag-3',
      'tag-4',
    ]);
    expect(input.first.id, 'tag-4', reason: '排序不改入参的顺序');
  });

  test('待办按状态与删除时间给出未完成、完成与已删除', () {
    final todo = PlanItem(
      id: 'plan-1',
      title: '复习第三章',
      startAt: DateTime.utc(2026, 12, 22, 8),
    );
    expect(todo.open, isTrue);
    expect(todo.done, isFalse);
    expect(todo.deleted, isFalse);
    expect(todo.isReview, isFalse);

    final review = PlanItem(
      id: 'plan-2',
      title: '复习错题',
      targets: const [PlanTarget.question('question-1', '题目')],
      status: PlanItemStatus.done,
    );
    expect(review.done, isTrue);
    expect(review.open, isFalse);
    expect(review.isReview, isTrue);

    final removed = PlanItem(
      id: 'plan-3',
      title: '旧待办',
      deletedAt: DateTime.utc(2026, 12, 22),
    );
    expect(removed.deleted, isTrue);
    expect(removed.open, isFalse, reason: '删掉的事项不再出现在首屏待办里');
    expect(removed.done, isFalse);
  });

  test('材料派生：标题即显示名，删除后不再计入，标签名按稳定顺序', () {
    final createdAt = DateTime.utc(2026, 12, 1);
    final material = Material(
      id: 'material-1',
      title: '线性代数讲义',
      tags: const [
        Tag(id: 'tag-2', title: 'Beta'),
        Tag(id: 'tag-1', title: 'Alpha', isPinned: true),
      ],
      createdAt: createdAt,
    );

    expect(material.label, '线性代数讲义');
    expect(material.deleted, isFalse);
    expect(material.tagNames, ['Alpha', 'Beta']);

    final retagged = material.copyWith(
      tags: const [Tag(id: 'tag-3', title: 'Gamma')],
    );
    expect(retagged.tagNames, ['Gamma']);
    expect(retagged.id, 'material-1');
    expect(retagged.title, '线性代数讲义');
    expect(retagged.createdAt, createdAt);

    final renamed = material.copyWith(goalId: 'tag-9');
    expect(renamed.goalId, 'tag-9');
    expect(renamed.tagNames, ['Alpha', 'Beta'], reason: '没改标签就保留');

    final removed = Material(
      id: 'material-2',
      title: '旧材料',
      deletedAt: DateTime.utc(2026, 12, 22),
    );
    expect(removed.deleted, isTrue);
  });

  test('页码占用异常说明第几页已有原文', () {
    final pageNo = 3;
    final taken = PageNumberTaken(pageNo);
    expect(taken.pageNo, 3);
    expect(taken, isA<Exception>());
    expect(taken.toString(), '第 3 页已有原文');
  });
}

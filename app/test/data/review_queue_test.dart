import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/question.dart';

import '../support/test_db.dart';

void main() {
  test('主动复习队列按课程与标签交集筛选，先到期再最久未更新', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final clock = MutableTestClock(DateTime.utc(2026, 12, 17, 9));
    final now = clock.now;
    final tasks = TaskRepository(db, clock: clock.call);
    final questions = QuestionRepository(db, clock: clock.call);
    final goal = await tasks.createGoal(title: '概率');
    final other = await tasks.createGoal(title: '线代');
    clock.advance(const Duration(minutes: 1));

    final due = await questions.create(
      goalId: goal,
      stem: '到期题',
      tags: const ['条件概率', '贝叶斯'],
      nextReviewAt: now.subtract(const Duration(hours: 1)),
    );
    clock.advance(const Duration(minutes: 1));

    final never = await questions.create(
      goalId: goal,
      stem: '没练过',
      tags: const ['条件概率', '贝叶斯'],
    );
    clock.advance(const Duration(minutes: 1));

    final onlyA = await questions.create(
      goalId: goal,
      stem: '只有第一个标签',
      tags: const ['条件概率'],
    );
    clock.advance(const Duration(minutes: 1));

    final old = await questions.create(
      goalId: goal,
      stem: '久未更新',
      mastery: QuestionMastery.mastered,
      tags: const ['条件概率', '贝叶斯'],
    );
    clock.advance(const Duration(minutes: 1));

    final elsewhere = await questions.create(
      goalId: other,
      stem: '别的课程',
      tags: const ['条件概率', '贝叶斯'],
      nextReviewAt: now.subtract(const Duration(hours: 1)),
    );
    clock.advance(const Duration(minutes: 1));

    var queue = await questions.reviewQueue(
      goalId: goal,
      tagNames: const ['条件概率', '贝叶斯'],
      now: now,
    );
    expect(queue.map((question) => question.id).toList(), [
      due,
      never,
      old,
    ], reason: '标签取交集，已掌握题也进队列；到期题排前，组内按最近更新时间升序');

    queue = await questions.reviewQueue(goalId: goal, now: now);
    expect(queue.map((question) => question.id).toList(), [
      due,
      never,
      onlyA,
      old,
    ], reason: '不选标签时列出课程内的全部题；到期题最先，其余按最近更新时间升序');

    queue = await questions.reviewQueue(now: now);
    expect(queue.map((question) => question.id).toSet(), {
      due,
      onlyA,
      never,
      old,
      elsewhere,
    });
  });
}

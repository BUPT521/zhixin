import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';

import '../support/test_db.dart';

void main() {
  test('分别替换常用标签与细标签时保留另一组关联，重新添加能恢复原关联', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final questions = QuestionRepository(db);
    final goal = await tasks.createGoal(title: '数学');
    final id = await questions.create(stem: '练习', goalId: goal, tags: ['导数']);

    await questions.setTags(id, ['积分']);
    final changed = (await questions.byId(id))!;
    expect(changed.goalId, goal);
    expect(changed.tagNames, unorderedEquals(['数学', '积分']));

    await questions.setGoal(id, null);
    expect((await questions.byId(id))!.tagNames, ['积分']);
    await questions.setGoal(id, goal);
    await questions.setTags(id, ['导数']);
    expect((await questions.byId(id))!.tagNames, unorderedEquals(['数学', '导数']));
  });
}

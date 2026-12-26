import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/continue_service.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/conversation.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

void main() {
  test('继续入口按最近活跃时间倒序返回，并带出首尾消息摘要', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var now = DateTime.utc(2026, 11, 10, 9);
    DateTime clock() => now;
    final conversations = ConversationRepository(db, clock: clock);
    final service = ContinueService(
      conversations: conversations,
      activity: _noActivity,
      runtime: testRuntime(policy: () => TimePolicy(clock: clock)),
    );

    now = DateTime.utc(2026, 11, 10, 10);
    final older = await conversations.create(title: '较早的讨论');
    await conversations.append(older, role: MessageRole.user, content: '较早的问题');

    now = DateTime.utc(2026, 11, 10, 11);
    final newer = await conversations.create(title: '条件概率');
    await conversations.append(
      newer,
      role: MessageRole.user,
      content: '条件概率怎么算',
    );
    now = DateTime.utc(2026, 11, 10, 11, 30);
    await conversations.append(
      newer,
      role: MessageRole.assistant,
      content: '先写出 P(A|B)=P(AB)/P(B)',
    );

    final entries = await service.load();

    expect(entries.map((entry) => entry.id), [newer, older]);
    expect(entries.first.displayTitle, '条件概率');
    expect(entries.last.preview, '较早的问题');
    expect(await service.load(limit: 1), hasLength(1));
  });

  test('只读前几条与读全库再排序得到同一份结果', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var now = DateTime.utc(2026, 11, 10, 8);
    DateTime clock() => now;
    final conversations = ConversationRepository(db, clock: clock);
    final service = ContinueService(
      conversations: conversations,
      activity: _noActivity,
      runtime: testRuntime(policy: () => TimePolicy(clock: clock)),
    );

    for (var index = 0; index < 4; index++) {
      now = DateTime.utc(2026, 11, 10, 9, index * 2);
      final id = await conversations.create(title: '讨论 $index');
      await conversations.append(
        id,
        role: MessageRole.user,
        content: '问题 $index',
      );
      if (index == 0) {
        now = DateTime.utc(2026, 11, 10, 13);
        await conversations.append(
          id,
          role: MessageRole.assistant,
          content: '最新回复',
        );
      }
    }

    final all = await service.load(limit: 20);
    final head = await service.load(limit: 3);

    expect(all.length, 4);
    expect(
      head.map((entry) => entry.id).toList(),
      all.take(3).map((entry) => entry.id).toList(),
    );
  });

  test('桌面保留同题的多条个人待办，关联的到期题不再另作复习建议', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final now = DateTime.utc(2026, 11, 10, 9);
    final activity = NowActivity(
      todoItems: const [
        PlanItem(
          id: 'a',
          title: '重做',
          targets: [PlanTarget.question('q', '题目')],
        ),
        PlanItem(
          id: 'b',
          title: '整理思路',
          targets: [PlanTarget.question('q', '题目')],
        ),
        PlanItem(id: 'c', title: '阅读讲义'),
      ],
      dueQuestions: [Question(id: 'q', nextReviewAt: now)],
    );
    final service = ContinueService(
      conversations: ConversationRepository(db),
      activity: _noActivity,
      upcoming: () async => activity,
      runtime: testRuntime(policy: () => TimePolicy(clock: () => now)),
    );

    final counts = await service.watchDesk().first;
    expect(counts.dueAt, isEmpty);
    expect(counts.todo, 3);
    expect(counts.todo + counts.dueAt.length, activity.todoRows.length);
  });

  test('订阅中的首页摘要在写入之后重读一次', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final now = DateTime.utc(2026, 11, 10, 9);
    final conversations = ConversationRepository(rig.db);
    final service = ContinueService(
      conversations: conversations,
      activity: _noActivity,
      runtime: testRuntime(
        policy: () => TimePolicy(clock: () => now),
        live: rig.db.live,
      ),
    );
    final homes = <NowHome>[];
    final subscription = service.watchHome().listen(homes.add);
    addTearDown(subscription.cancel);

    await _settle(rig);
    expect(homes, hasLength(1), reason: '订阅之后先读一次');
    expect(homes.single.recentDiscussions, isEmpty);
    expect(homes.single.activity.isEmpty, isTrue);

    await conversations.create(title: '一条讨论');
    await _settle(rig);
    expect(homes, hasLength(2), reason: '讨论写入之后重读一次');
    expect(homes.last.recentDiscussions.single.title, '一条讨论');
  });

  test('按编号读取讨论与读取数据代次经继续服务转发', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final conversations = ConversationRepository(db);
    final service = ContinueService(
      conversations: conversations,
      activity: _noActivity,
      runtime: testRuntime(dataEpoch: () => 7),
    );

    final id = await conversations.create(title: '按编号读取的讨论');
    final ConversationRecord? record = await service.conversation(id);
    expect(record, isNotNull);
    expect(record!.id, id);
    expect(record.title, '按编号读取的讨论');
    expect(await service.conversation('missing'), isNull);
    expect(service.dataEpoch, 7);
  });

  test('求助线程不进入首屏最近讨论，按编号仍能读取', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    var now = DateTime.utc(2026, 11, 10, 9);
    DateTime clock() => now;
    final conversations = ConversationRepository(db, clock: clock);
    final service = ContinueService(
      conversations: conversations,
      activity: _noActivity,
      runtime: testRuntime(policy: () => TimePolicy(clock: clock)),
    );
    final questionId = await QuestionRepository(
      db,
      clock: clock,
    ).create(stem: '求助线程对应的题目');
    final attempt = await AttemptRepository(
      db,
      clock: clock,
    ).ensureOpen(questionId);

    final free = await conversations.create(title: '自由讨论');
    await conversations.append(free, role: MessageRole.user, content: '一个问题');
    // 求助线程的最后消息更晚，不过滤会挤到首屏最前。
    now = DateTime.utc(2026, 11, 10, 10);
    final help = await conversations.create(
      title: '这次作答的求助',
      attemptId: attempt.id,
    );
    await conversations.append(help, role: MessageRole.user, content: '帮我看看');

    final home = await service.loadHome();

    expect(home.recentDiscussions.map((record) => record.id), [free]);
    expect((await service.conversation(help))!.attemptId, attempt.id);
  });
}

/// 首页活动摘要：这组用例只看继续入口，活动一律为空。
Future<NowActivity> _noActivity() async => const NowActivity();

/// 等订阅的重读跑完：提交之后发出的表变更通知、跟随的读取与回填都排在应用
/// 自己的访问队列上，队列空下来且这一轮没有新的访问排队才算静下来。
Future<void> _settle(TestRig rig) async {
  final gate = rig.db.gate;
  var seen = -1;
  while (seen != gate.accessCount) {
    seen = gate.accessCount;
    await Future<void>.delayed(Duration.zero);
    await gate.whenIdle();
    await Future<void>.delayed(Duration.zero);
  }
}

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/live_queries.dart';
import 'package:zhixin/data/repository/task_repository.dart';

import '../support/test_db.dart';

/// 跟随写入更新的读取（ADR-0014）：通知按提交里改到的表发送，提交之后才到达。
void main() {
  test('提交之后按表通知，订阅中的读取重跑一次', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final values = <List<String>>[];
    final subscription = rig.db
        .watch(
          tables: const {'plan_item'},
          read: () async => [
            for (final item in await tasks.items(includeDone: false))
              item.title,
          ],
        )
        .listen(values.add);
    addTearDown(subscription.cancel);

    await _settle(rig);
    expect(values, hasLength(1), reason: '订阅之后先读一次');
    expect(values.single, isEmpty);

    await tasks.createItem(title: '线性代数作业');
    await _settle(rig);
    expect(values, hasLength(2), reason: '事项写入之后重读一次');
    expect(values.last, ['线性代数作业']);

    // 只改到目标，不碰事项：订阅事项的读取不重跑。
    await tasks.createGoal(title: '概率论期末');
    await _settle(rig);
    expect(values, hasLength(2));

    await tasks.createItem(title: '概率论作业');
    await _settle(rig);
    expect(values, hasLength(3));
    expect(values.last, containsAll(['线性代数作业', '概率论作业']));
  });

  test('回滚的命令不通知，没有净变化的写入也不通知', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final item = await tasks.createItem(title: '读一章');

    final values = <int>[];
    final subscription = rig.db
        .watch(
          tables: const {'plan_item'},
          read: () async => (await tasks.items(includeDone: false)).length,
        )
        .listen(values.add);
    addTearDown(subscription.cancel);
    await _settle(rig);
    expect(values, [1]);

    await expectLater(
      rig.transactions.run((txn) async {
        await tasks.createItem(title: '回滚的事项', transaction: txn);
        throw StateError('回滚这次写入');
      }),
      throwsA(isA<StateError>()),
    );
    await _settle(rig);
    expect(values, [1], reason: '回滚的写入没有形成提交，不通知');

    // 空事务没有触动任何业务表，也不发送通知。
    expect(item, isNotEmpty);
    await rig.db.runWrite((txn, touched) async {});
    await _settle(rig);
    expect(values, [1], reason: '没有写入时不通知');
  });

  test('换库之后按全部表补发一次，订阅中的页面在新库上重读', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final values = <int>[];
    final subscription = rig.db
        .watch(
          tables: const {'learning_goal'},
          read: () async => (await tasks.goals()).length,
        )
        .listen(values.add);
    addTearDown(subscription.cancel);
    await _settle(rig);
    expect(values, [0]);

    await tasks.createGoal(title: '第二学期');
    await _settle(rig);
    expect(values, [0, 1]);

    // 整库恢复与清空换掉连接之后由应用根调用它：全部表补发一次。
    rig.db.connectionReplaced();
    await _settle(rig);
    expect(values, [0, 1, 1]);
  });

  test('多个订阅者各自重读，退订之后不再重跑', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final tasks = TaskRepository(rig.db);
    final first = <int>[];
    final second = <int>[];
    final one = rig.db
        .watch(
          tables: const {'plan_item'},
          read: () async => (await tasks.items(includeDone: false)).length,
        )
        .listen(first.add);
    final two = rig.db
        .watch(
          tables: const {'plan_item'},
          read: () async => (await tasks.items(includeDone: false)).length,
        )
        .listen(second.add);
    addTearDown(one.cancel);
    addTearDown(two.cancel);
    await _settle(rig);

    await tasks.createItem(title: '一起看');
    await _settle(rig);
    expect(first, [0, 1]);
    expect(second, [0, 1]);

    await one.cancel();
    await tasks.createItem(title: '再看一次');
    await _settle(rig);
    expect(first, [0, 1], reason: '退订之后的读取不再重跑');
    expect(second, [0, 1, 2]);
  });

  test('重读进行中接连的变更只补读一次，不为每批变更各发一次查询', () async {
    final changes = StreamController<TableChange>.broadcast();
    addTearDown(changes.close);
    final gates = <Completer<void>>[];
    var reads = 0;
    final values = <int>[];
    final queries = LiveQueries(
      changes: changes.stream,
      run: <T>(Future<T> Function() read) => read(),
    );
    void publish() =>
        changes.add(TableChange(const {'plan_item'}, Zone.current));
    final subscription = queries
        .watch<int>(
          tables: const {'plan_item'},
          read: () async {
            final gate = Completer<void>();
            gates.add(gate);
            final current = ++reads;
            await gate.future;
            return current;
          },
        )
        .listen(values.add);
    addTearDown(subscription.cancel);

    await _tick();
    expect(reads, 1, reason: '订阅之后先读一次');
    gates.single.complete();
    await _tick();
    expect(values, [1]);

    publish();
    await _tick();
    expect(reads, 2, reason: '变更开始时这次读取还在进行');
    // 读取还卡着的时候又来三批变更：只应记下一个待刷新。
    publish();
    await _tick();
    publish();
    await _tick();
    publish();
    await _tick();
    expect(reads, 2, reason: '读不完期间不再发起新的查询');

    gates[1].complete();
    await _tick();
    gates[2].complete();
    await _tick();
    expect(values, [1, 2, 3]);
    expect(reads, 3, reason: '三次变更合并成一次补读');
  });
}

/// 让通知、读取与回填各推进一轮：不依赖真实时间，只靠事件循环排队。
Future<void> _tick() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

/// 等订阅的重读跑完：提交之后发出的表变更通知、跟随的读取与回填都排在应用
/// 自己的访问队列上，队列空下来且这一轮没有新的访问排队才算静下来。
Future<void> _settle(TestRig rig) async {
  final gate = rig.db.gate;
  var seen = -1;
  while (seen != gate.accessCount) {
    seen = gate.accessCount;
    // 让通知与重读先进入访问队列，再等它们读完，最后让回填排到队尾。
    await Future<void>.delayed(Duration.zero);
    await gate.whenIdle();
    await Future<void>.delayed(Duration.zero);
  }
}

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/live_queries.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/rules/read_visibility.dart';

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

  test('建立订阅时隐藏先预读一次，此后的变更不再查询，重新可见补读一次', () async {
    final changes = StreamController<TableChange>.broadcast();
    addTearDown(changes.close);
    final visible = _Visibility(false);
    var reads = 0;
    var version = 0;
    final values = <int>[];
    final queries = LiveQueries(
      changes: changes.stream,
      run: <T>(Future<T> Function() read) => read(),
    );
    final subscription = queries
        .watch<int>(
          tables: const {'plan_item'},
          read: () async {
            reads++;
            return version;
          },
          visible: visible,
        )
        .listen(values.add);
    addTearDown(subscription.cancel);

    await _tick();
    expect(reads, 1, reason: '预读保留一次首读，第一次切过去不停在骨架');
    expect(values, [0]);

    // 隐藏期间连着三批变更：一次查询都不再发，只记一次失效。
    for (var i = 0; i < 3; i++) {
      version++;
      changes.add(TableChange(const {'plan_item'}, Zone.current));
      await _tick();
    }
    expect(reads, 1, reason: '预读之后隐藏期间零查询');
    expect(values, [0]);

    visible.value = true;
    await _tick();
    expect(reads, 2, reason: '重新可见只补读一次');
    expect(values, [0, 3], reason: '补读拿到隐藏期间的最后一次结果');

    // 可见之后按原有规则重读；最后一批变更仍只有一次查询。
    version++;
    changes.add(TableChange(const {'plan_item'}, Zone.current));
    await _tick();
    expect(reads, 3);
    expect(values, [0, 3, 4]);

    await subscription.cancel();
    visible.value = false;
    visible.value = true;
    await _tick();
    expect(reads, 3, reason: '退订之后显示状态变化不再触发读取');
  });

  test('可见时读过的订阅切走之后零查询：20 批变更只补读一次', () async {
    final changes = StreamController<TableChange>.broadcast();
    addTearDown(changes.close);
    final visible = _Visibility(true);
    var reads = 0;
    var version = 0;
    final values = <int>[];
    final queries = LiveQueries(
      changes: changes.stream,
      run: <T>(Future<T> Function() read) => read(),
    );
    final subscription = queries
        .watch<int>(
          tables: const {'plan_item'},
          read: () async {
            reads++;
            return version;
          },
          visible: visible,
        )
        .listen(values.add);
    addTearDown(subscription.cancel);

    await _tick();
    expect(reads, 1, reason: '可见时先读一次');

    // 切到别的页签之后连来二十批变更。
    visible.value = false;
    for (var i = 0; i < 20; i++) {
      version++;
      changes.add(TableChange(const {'plan_item'}, Zone.current));
      await _tick();
    }
    expect(reads, 1, reason: '隐藏期间零查询');

    visible.value = true;
    await _tick();
    expect(reads, 2, reason: '二十批变更合并成一次补读');
    expect(values, [0, 20], reason: '补读拿到最后一次变更之后的结果');
  });

  test('读取进行中切走：这一轮读完不再补读，重新可见后补读一次', () async {
    final changes = StreamController<TableChange>.broadcast();
    addTearDown(changes.close);
    final visible = _Visibility(true);
    final gates = <Completer<void>>[];
    var reads = 0;
    final values = <int>[];
    final queries = LiveQueries(
      changes: changes.stream,
      run: <T>(Future<T> Function() read) => read(),
    );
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
          visible: visible,
        )
        .listen(values.add);
    addTearDown(subscription.cancel);

    await _tick();
    expect(reads, 1);
    gates[0].complete();
    await _tick();
    expect(values, [1]);

    changes.add(TableChange(const {'plan_item'}, Zone.current));
    await _tick();
    expect(reads, 2, reason: '可见时变更照常重读');

    // 读取还没完成就切到别的页签，随后又有两批变更。
    visible.value = false;
    changes.add(TableChange(const {'plan_item'}, Zone.current));
    await _tick();
    changes.add(TableChange(const {'plan_item'}, Zone.current));
    await _tick();
    expect(reads, 2, reason: '切走之后不再发起新的查询');

    // 这一轮读完只回填它自己的结果，剩余变更留到重新可见时一次补上。
    gates[1].complete();
    await _tick();
    expect(values, [1, 2]);
    expect(reads, 2, reason: '切走之后不再补读');

    visible.value = true;
    await _tick();
    expect(reads, 3);
    gates[2].complete();
    await _tick();
    expect(values, [1, 2, 3]);
  });

  test('换库补发的全部表通知在隐藏期间只记失效，重新可见补读一次', () async {
    final changes = TableChanges();
    addTearDown(changes.close);
    final visible = _Visibility(false);
    var reads = 0;
    var version = 0;
    final values = <int>[];
    final queries = LiveQueries(
      changes: changes.stream,
      run: <T>(Future<T> Function() read) => read(),
    );
    final subscription = queries
        .watch<int>(
          tables: const {'plan_item'},
          read: () async {
            reads++;
            return version;
          },
          visible: visible,
        )
        .listen(values.add);
    addTearDown(subscription.cancel);

    await _tick();
    expect(reads, 1, reason: '预读保留一次首读');

    // 整库恢复与清空换掉连接之后按全部表补发一次：隐藏时同样只记失效。
    version = 1;
    changes.connectionReplaced();
    await _tick();
    expect(reads, 1, reason: '隐藏期间换库也不查询');

    visible.value = true;
    await _tick();
    expect(reads, 2, reason: '重新可见补读一次');
    expect(values, [0, 1], reason: '在新库上读到最新结果');

    // 可见时换库仍然立即重读一次，和改动前一致。
    version = 2;
    changes.connectionReplaced();
    await _tick();
    expect(reads, 3);
    expect(values, [0, 1, 2]);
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

/// 可控的页面显隐：用例直接切换，用来数隐藏期间的查询次数。
class _Visibility implements ReadVisibility {
  _Visibility(this._value);

  bool _value;
  final List<void Function()> _listeners = [];

  @override
  bool get value => _value;

  set value(bool next) {
    if (_value == next) return;
    _value = next;
    for (final listener in List<void Function()>.of(_listeners)) {
      listener();
    }
  }

  @override
  void addListener(void Function() listener) => _listeners.add(listener);

  @override
  void removeListener(void Function() listener) => _listeners.remove(listener);
}

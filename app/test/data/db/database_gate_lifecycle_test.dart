import 'dart:async';

import 'package:drift/drift.dart' show DatabaseConnectionUser;
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/drift/drift_raw.dart';
import 'package:zhixin/data/db/guarded_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';

import '../../support/test_db.dart';

/// 假的后台数据库隔离区：只关心“有没有把它转交给当前事务/外层连接”。
class _FakeWorker implements DatabaseIsolateWorker {
  int calls = 0;

  @override
  Future<Set<String>> currentAssetHashes() async {
    calls++;
    return {'asset-a', 'asset-b'};
  }
}

/// 没有后台隔离区能力的原始执行器；功能与只读副本同构，只用来验“取不到就返回空”。
class _PlainDatabase implements RawDatabase {
  @override
  DatabaseConnectionUser? get driftConnection => null;

  @override
  Future<int> execute(String sql, [List<Object?>? arguments]) async => 0;

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async => const [];

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      throw UnimplementedError();

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      throw UnimplementedError();

  @override
  Future<T> transaction<T>(Future<T> Function(RawExecutor txn) action) =>
      action(this);

  @override
  Future<T> withoutForeignKeys<T>(Future<T> Function() action) => action();

  @override
  Future<void> close() async {}
}

void main() {
  group('访问门的停写与关库', () {
    test('停写区内再要停写直接执行，共享区内要停写按用法报错', () async {
      final gate = DatabaseGate();

      // 停写区里再取停写：同一调用链已经是独占方，直接执行，不自己等自己。
      expect(
        await gate.writeBarrier(() => gate.writeBarrier(() async => '内层结果')),
        '内层结果',
      );

      await gate.shared(() async {
        await expectLater(
          gate.writeBarrier(() async {}),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              '共享访问还没结束，不能发起停写',
            ),
          ),
        );
      });

      // 停写区结束之后照常可以再取。
      expect(await gate.writeBarrier(() async => 3), 3);
      expect(gate.idle, isTrue);
    });

    test('停止接单之后停写、共享读取与独占都说明连接已关闭', () async {
      final gate = DatabaseGate();
      gate.stopAccepting();
      expect(gate.closed, isTrue);

      final closed = isA<StateError>().having(
        (error) => error.message,
        'message',
        '数据库连接已关闭',
      );
      await expectLater(gate.writeBarrier(() async {}), throwsA(closed));
      await expectLater(gate.shared(() async {}), throwsA(closed));
      await expectLater(gate.exclusive(() async {}), throwsA(closed));
    });

    test('停止接单时排队的停写者收到关闭错误，在途写者照常收尾', () async {
      final gate = DatabaseGate();
      final started = Completer<void>();
      final release = Completer<void>();
      final writer = gate.exclusive(() async {
        started.complete();
        await release.future;
      });
      await started.future;

      final barrier = gate.writeBarrier<void>(() async {});
      gate.stopAccepting();
      await expectLater(
        barrier,
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            '数据库连接已关闭',
          ),
        ),
      );

      release.complete();
      await writer;
      expect(gate.idle, isTrue, reason: '在途写者结束后队列要清空');
    });

    test('门外安排的收尾动作立即执行，关库取写权时先跑已排定的收尾动作', () async {
      final gate = DatabaseGate();
      final log = <String>[];
      // 不在任何门权限内：收尾动作当场执行。
      gate.scheduleAfterExclusive(() => log.add('当场'));
      expect(log, ['当场']);

      final started = Completer<void>();
      final release = Completer<void>();
      final writer = gate.exclusive(() async {
        gate.scheduleAfterExclusive(() => log.add('收尾'));
        started.complete();
        await release.future;
      });
      await started.future;
      // 关库请求排在在途写者之后：先拿到的写权要转交给关库流程，收尾动作跟着它跑。
      final closing = gate.closeExclusive(() async => log.add('关库'));
      await Future<void>.delayed(Duration.zero);
      expect(log, ['当场'], reason: '写者还没结束，关库动作不能提前跑');

      release.complete();
      await writer;
      await closing;
      expect(log, ['当场', '收尾', '关库']);
      expect(gate.idle, isTrue);
    });
  });

  group('守卫数据库的收尾与关闭', () {
    test('还没打开底层连接时也能关闭访问门，重复调用返回同一个 Future', () async {
      final rig = await openTestRig();
      addTearDown(rig.close);
      final gate = rig.db.gate;
      expect(gate.closed, isFalse);

      final first = rig.db.closeGate();
      final second = rig.db.closeGate();
      expect(identical(first, second), isTrue, reason: '关库只应真正执行一次');
      await first;

      expect(gate.closed, isTrue);
      await expectLater(
        rig.db.rawQuery('SELECT 1'),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            '数据库连接已关闭',
          ),
        ),
      );
    });

    test('事务里再开事务、在事务里执行维护语句都被拒绝', () async {
      final rig = await openTestRig();
      addTearDown(rig.close);

      await expectLater(
        rig.db.transaction((txn) async {
          await rig.db.transaction((inner) async {});
        }),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('不能嵌套'),
          ),
        ),
      );

      await expectLater(
        rig.db.transaction((txn) async {
          await rig.db.runExclusiveStatement('PRAGMA incremental_vacuum');
        }),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            '维护语句要在事务之外执行',
          ),
        ),
      );

      // 事务之外执行同一条维护语句是允许的：它在独占锁里直接落到当前连接。
      await rig.db.runExclusiveStatement('PRAGMA incremental_vacuum');
      expect(rig.db.gate.idle, isTrue);
    });

    test('写事务里的 execute 与 writeGenerated 复用当前事务，不再排新的写锁', () async {
      final rig = await openTestRig();
      addTearDown(rig.close);
      final gate = rig.db.gate;

      final written = await rig.db.transaction((txn) async {
        final inserted = await rig.db.execute(
          "INSERT INTO app_meta (key, value, updated_at) "
          "VALUES ('inside_execute', '1', '2026-12-22T00:00:00.000Z')",
        );
        final generated = await rig.db.writeGenerated<int>((db) async {
          await db.customStatement(
            "INSERT INTO app_meta (key, value, updated_at) "
            "VALUES ('inside_generated', '2', '2026-12-22T00:00:00.000Z')",
          );
          return 2;
        });
        expect(rig.db.driftConnection, isNotNull, reason: '事务里取的是当前事务的连接');
        return (inserted, generated);
      });
      expect(written.$1, greaterThan(0), reason: '插入返回新行编号');
      expect(written.$2, 2);

      final rows = await rig.db.rawQuery(
        "SELECT key FROM app_meta WHERE key LIKE 'inside_%' ORDER BY key",
      );
      expect(rows.map((row) => row['key']), [
        'inside_execute',
        'inside_generated',
      ]);
      expect(gate.idle, isTrue);
      // 事务之外 execute 会自己开一笔写事务。
      await rig.db.execute(
        "INSERT INTO app_meta (key, value, updated_at) "
        "VALUES ('outside', '3', '2026-12-22T00:00:00.000Z')",
      );
      expect(rig.db.raw, same(rig.db), reason: 'raw 入口就是这一个对象');
      expect(gate.idle, isTrue);
    });

    test('收尾行回调抛错转给诊断回调，没有诊断回调时交给所在错误区', () async {
      final rig = await openTestRig();
      addTearDown(rig.close);
      final recorded = <Object>[];
      rig.db.onCommitted = (_) {};
      rig.db.onCommittedWithRows = (tables, rows) {
        throw StateError('行明细回调失败');
      };
      rig.db.onCommitError = (error, stack) => recorded.add(error);

      await rig.db.transaction((txn) async {
        // 走守卫对象的入口，受影响表才会被登记，提交收尾回调才会触发。
        await rig.db.execute(
          "INSERT INTO app_meta (key, value, updated_at) "
          "VALUES ('hook', '1', '2026-12-22T00:00:00.000Z')",
        );
      });
      await rig.db.gate.whenIdle();

      expect(recorded, hasLength(1));
      expect(
        (recorded.single as StateError).message,
        '行明细回调失败',
        reason: '已提交的写入不受收尾回调影响',
      );
      expect(
        await rig.db.rawQuery(
          "SELECT COUNT(*) AS n FROM app_meta WHERE key = 'hook'",
        ),
        [
          {'n': 1},
        ],
      );

      // 没有诊断回调时，异常交给提交收尾所在的错误区，不能让写入失败。
      final uncaught = <Object>[];
      await runZonedGuarded(() async {
        final bare = await openTestRig();
        bare.db.onCommitted = (_) => throw StateError('没有诊断回调');
        try {
          await bare.db.transaction((txn) async {
            await bare.db.execute(
              "INSERT INTO app_meta (key, value, updated_at) "
              "VALUES ('hook2', '1', '2026-12-22T00:00:00.000Z')",
            );
          });
          await bare.db.gate.whenIdle();
        } finally {
          await bare.close();
        }
      }, (error, stack) => uncaught.add(error));

      expect(uncaught, hasLength(1));
      expect((uncaught.single as StateError).message, '没有诊断回调');
    });

    test('后台隔离区能力在事务里取当前事务的 worker，没有 worker 时返回空', () async {
      final worker = _FakeWorker();
      final app = AppDatabase.memory();
      final raw = DriftRawDatabase(app, worker: worker);
      final db = GuardedDatabase(gate: DatabaseGate(), resolve: () => raw);
      addTearDown(db.close);

      final outer = db.isolateWorker;
      expect(outer, isNotNull);
      expect(await outer!.currentAssetHashes(), {'asset-a', 'asset-b'});
      expect(worker.calls, 1);

      // 事务里直接复用当前事务的隔离区能力，不再包一层守卫。
      await db.transaction((txn) async {
        final active = db.isolateWorker;
        expect(active, isNotNull);
        expect(await active!.currentAssetHashes(), {'asset-a', 'asset-b'});
      });
      expect(worker.calls, 2);

      // 底层连接没有隔离区能力时按“不支持”返回空，而不是造一个假能力。
      final plain = GuardedDatabase(
        gate: DatabaseGate(),
        resolve: () => _PlainDatabase(),
      );
      expect(plain.isolateWorker, isNull);
    });

    test('在独占区里永久关库：访问门保持关闭，重复关库不重跑', () async {
      final raw = await openTestDb();
      final db = GuardedDatabase(gate: DatabaseGate(), resolve: () => raw);
      final gate = db.gate;

      await gate.exclusive(() async {
        await db.close(permanent: true);
        expect(gate.holdsExclusive, isTrue, reason: '独占区内关库不释放本次租约');
      });
      expect(gate.closed, isTrue);

      final again = db.close(permanent: true);
      await again;
      await expectLater(gate.shared(() async {}), throwsA(isA<StateError>()));
    });
  });
}

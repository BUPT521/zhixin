import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnectionUser;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/guarded_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/root_zone.dart';
import 'package:zhixin/data/db/sql.dart';

import '../../support/test_db.dart';

/// 记录 rawQuery 落在哪个执行器上；外层连接与事务执行器各一份。
class _CountingExecutor implements RawExecutor {
  _CountingExecutor(this.label);

  final String label;
  final List<String> queries = [];

  @override
  DatabaseConnectionUser? get driftConnection => null;

  @override
  Future<int> execute(String sql, [List<Object?>? arguments]) async => 0;

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    queries.add(sql);
    return [
      {'source': label},
    ];
  }

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      throw UnimplementedError();

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      throw UnimplementedError();
}

class _FakeDatabase implements RawDatabase {
  final _CountingExecutor outer = _CountingExecutor('outer');
  late _CountingExecutor transactionExecutor;
  int transactions = 0;

  @override
  DatabaseConnectionUser? get driftConnection => null;

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) => outer.rawQuery(sql, arguments);

  @override
  Future<int> execute(String sql, [List<Object?>? arguments]) =>
      outer.execute(sql, arguments);

  @override
  Future<T> selectGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      throw UnimplementedError();

  @override
  Future<T> writeGenerated<T>(Future<T> Function(AppDatabase db) query) =>
      throw UnimplementedError();

  @override
  Future<T> transaction<T>(Future<T> Function(RawExecutor txn) action) {
    transactions++;
    transactionExecutor = _CountingExecutor('txn');
    return action(transactionExecutor);
  }

  @override
  Future<T> withoutForeignKeys<T>(Future<T> Function() action) => action();

  @override
  Future<void> close() async {}
}

void main() {
  test('提交时登记的独立读先于已排队的写者，普通读仍排在写者之后', () async {
    final gate = DatabaseGate();
    final order = <String>[];
    final started = Completer<void>();
    final proceed = Completer<void>();
    late Future<void> read;
    final first = gate.exclusive(() async {
      started.complete();
      await proceed.future;
      read = gate.shared(() async {
        await Future<void>.delayed(Duration.zero);
        order.add('commit');
      }, newReader: true);
    });
    await started.future;
    final writer = gate.exclusive(() async => order.add('writer'));
    final other = gate.shared(() async => order.add('other'));
    proceed.complete();
    await first;
    await Future.wait([writer, read, other]);
    expect(order, ['commit', 'writer', 'other']);
    expect(gate.idle, isTrue);
  });

  test('事务内的 rawQuery 使用当前事务执行器', () async {
    final fake = _FakeDatabase();
    final db = GuardedDatabase(gate: DatabaseGate(), resolve: () => fake);

    final inside = await db.transaction(
      (txn) => db.rawQuery('SELECT 1 FROM app_meta'),
    );

    expect(fake.transactions, 1);
    expect(fake.transactionExecutor.queries, ['SELECT 1 FROM app_meta']);
    expect(fake.outer.queries, isEmpty);
    expect(inside.single['source'], 'txn');
  });

  test('事务之外的 rawQuery 走外层连接', () async {
    final fake = _FakeDatabase();
    final db = GuardedDatabase(gate: DatabaseGate(), resolve: () => fake);

    final rows = await db.rawQuery('SELECT 1 FROM app_meta');

    expect(fake.outer.queries, ['SELECT 1 FROM app_meta']);
    expect(rows.single['source'], 'outer');
  });

  test('driftConnection 在事务内外都取当前主库连接', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);

    // 事务之外也是当前主库，按连接直接读的统计不需要事务也能读到。
    expect(rig.db.driftConnection, isA<AppDatabase>());
    expect(rig.db.driftConnection, same(rig.raw.driftConnection));

    final inside = await rig.db.runWrite(
      (txn, _) async => rig.db.driftConnection,
    );
    expect(inside, isA<AppDatabase>());
  });

  test('只读副本没有 drift 连接，取连接时报用法错误', () async {
    final directory = await Directory.systemTemp.createTemp('zhixin_readonly');
    addTearDown(() => directory.delete(recursive: true));
    final path = p.join(directory.path, 'copy.db');
    final writable = sqlite.sqlite3.open(path)..close();
    expect(writable, isNotNull);

    final copy = openReadOnlyDatabase(path);
    addTearDown(copy.close);
    expect(copy.driftConnection, isNull);
    expect(() => requireAppDatabase(copy), throwsStateError);
  });

  test('两个独立的门交叉调用互不绕过队列，事务内本门重入仍直接放行', () async {
    final gateA = DatabaseGate();
    final gateB = DatabaseGate();
    final bEntered = Completer<void>();
    final bRelease = Completer<void>();
    final order = <String>[];

    final bWriter = gateB.exclusive(() async {
      order.add('b-writer-start');
      bEntered.complete();
      await bRelease.future;
      order.add('b-writer-end');
    });
    await bEntered.future;

    await gateA.exclusive(() async {
      expect(gateA.holdsExclusive, isTrue);
      expect(gateB.holdsExclusive, isFalse);
      expect(gateB.holdsShared, isFalse);

      // 本门内合法重入不阻塞。
      await gateA.exclusive(() async {
        order.add('a-nested-exclusive');
      });
      await gateA.shared(() async {
        order.add('a-nested-shared');
      });

      final before = gateB.accessCount;
      final bShared = gateB.shared(() async {
        order.add('b-shared-after-writer');
      });
      final bExclusive = gateB.exclusive(() async {
        order.add('b-exclusive-after-writer');
      });
      expect(gateB.accessCount, before + 2);
      expect(order, [
        'b-writer-start',
        'a-nested-exclusive',
        'a-nested-shared',
      ], reason: 'B 门持有写锁时，A 门独占区对 B 门的读写必须排队等待');

      bRelease.complete();
      await bShared;
      await bExclusive;
    });
    await bWriter;
    expect(order, [
      'b-writer-start',
      'a-nested-exclusive',
      'a-nested-shared',
      'b-writer-end',
      'b-exclusive-after-writer',
      'b-shared-after-writer',
    ]);
  });

  test('离开作用域的独占或共享凭据与定时器失效，不再绕过新写者', () async {
    final gate = DatabaseGate();
    late Zone capturedExclusiveZone;
    late Zone capturedSharedZone;
    final staleTimerRan = Completer<bool>();
    final secondWriterRelease = Completer<void>();
    final secondWriterEntered = Completer<void>();

    await gate.exclusive(() async {
      capturedExclusiveZone = Zone.current;
      await runWithRealAsync(() async {
        Timer.run(() {
          staleTimerRan.complete(gate.holdsExclusive || gate.holdsShared);
        });
      });
    });
    await gate.shared(() async {
      capturedSharedZone = Zone.current;
    });

    expect(await staleTimerRan.future, isFalse);
    capturedExclusiveZone.run(() {
      expect(gate.holdsExclusive, isFalse);
      expect(gate.holdsShared, isFalse);
    });
    capturedSharedZone.run(() {
      expect(gate.holdsShared, isFalse);
      expect(gate.holdsExclusive, isFalse);
    });

    var writerFinished = false;
    final writer = gate.exclusive(() async {
      secondWriterEntered.complete();
      await secondWriterRelease.future;
      writerFinished = true;
    });
    await secondWriterEntered.future;

    var queuedReadRan = false;
    final before = gate.accessCount;
    final lateRead = capturedExclusiveZone.run(
      () => gate.shared(() async {
        expect(writerFinished, isTrue);
        queuedReadRan = true;
      }),
    );
    expect(gate.accessCount, before + 1);
    expect(queuedReadRan, isFalse, reason: '旧凭据离开独占区后已失效，新写者持锁时必须排队');

    secondWriterRelease.complete();
    await lateRead;
    await writer;
    expect(queuedReadRan, isTrue);
  });

  test('共享区与 newReader 禁止升级独占，回滚无通知且最外层写锁释放后才跑提交收尾', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);

    // 1. 共享区拒绝升级，外层独占内通过 newReader 取得读权后也只继承读权。
    final gate = rig.db.gate;
    await gate.shared(() async {
      expect(gate.holdsShared, isTrue);
      expect(gate.holdsExclusive, isFalse);
      await expectLater(
        gate.exclusive(() async {}),
        throwsA(isA<StateError>()),
      );
    });

    var newReaderSawExclusive = true;
    Object? newReaderUpgradeError;
    late Future<void> childRead;
    await gate.exclusive(() async {
      final before = gate.accessCount;
      final outer = Zone.current;
      childRead = gate.shared(() async {
        expect(
          outer.run(() => gate.holdsExclusive),
          isFalse,
          reason: '外层写锁已释放',
        );
        newReaderSawExclusive = gate.holdsExclusive;
        try {
          await gate.exclusive(() async {});
        } catch (error) {
          newReaderUpgradeError = error;
        }
      }, newReader: true);
      expect(gate.accessCount, before + 1);
      // 必须等外层独占退出才会被放行。
      expect(newReaderUpgradeError, isNull);
    });
    await childRead;
    expect(newReaderSawExclusive, isFalse);
    expect(newReaderUpgradeError, isA<StateError>());

    // 2. 提交通知清除了门权限，LiveQueries 重读只持有共享读权；回滚无通知与收尾。
    final changeZones = <Zone>[];
    final subscription = rig.db.live.changes.listen((change) {
      changeZones.add(change.zone);
    });
    addTearDown(subscription.cancel);

    bool? liveSawExclusive;
    bool? liveSawShared;
    Object? liveUpgradeError;
    final liveValues = <int>[];
    final initialRead = Completer<void>();
    final committedRead = Completer<void>();
    final liveSub = rig.db
        .watch<int>(
          tables: const {'tag'},
          read: () async {
            liveSawExclusive = gate.holdsExclusive;
            liveSawShared = gate.holdsShared;
            try {
              await gate.exclusive(() async {});
            } catch (error) {
              liveUpgradeError = error;
            }
            final rows = await rig.db.rawQuery('SELECT COUNT(*) AS c FROM tag');
            return (rows.single['c']! as num).toInt();
          },
        )
        .listen((value) {
          liveValues.add(value);
          if (liveValues.length == 1) initialRead.complete();
          if (liveValues.length == 2) committedRead.complete();
        });
    addTearDown(liveSub.cancel);
    await initialRead.future;
    expect(liveValues, [0]);

    // 回滚事务不发布变更，也不调用 onCommitted。
    final committed = <Set<String>>[];
    rig.db.onCommitted = committed.add;
    await expectLater(
      rig.db.runWrite((txn, _) async {
        await insertRow(txn, 'tag', {
          'id': 'goal-rollback',
          'name': '会被回滚',
          'created_at': '2026-12-01T10:00:00',
          'updated_at': '2026-12-01T10:00:00',
        });
        throw StateError('故意回滚');
      }),
      throwsA(isA<StateError>()),
    );
    expect(committed, isEmpty);
    expect(changeZones, isEmpty);

    // 3. 外层 gate.exclusive 包裹 runWrite 时，onCommitted 推迟到最外层写锁释放后，
    //    且自身无独占/共享权限；维护回调抛错转入 onCommitError，不影响已提交写入。
    bool? callbackHoldsExclusive;
    bool? callbackHoldsShared;
    var committedInsideOuter = false;
    final recordedErrors = <Object>[];
    rig.db.onCommitted = (tables) {
      callbackHoldsExclusive = gate.holdsExclusive;
      callbackHoldsShared = gate.holdsShared;
      committed.add(tables);
      throw StateError('维护收尾异常');
    };
    rig.db.onCommitError = (error, _) => recordedErrors.add(error);

    await gate.exclusive(() async {
      await insertRow(rig.db, 'tag', {
        'id': 'goal-outer-1',
        'name': '外层写锁内写入',
        'created_at': '2026-12-01T10:00:00',
        'updated_at': '2026-12-01T10:00:00',
      });
      committedInsideOuter = committed.isNotEmpty;
    });
    expect(committedInsideOuter, isFalse);
    expect(committed, hasLength(1));
    expect(callbackHoldsExclusive, isFalse);
    expect(callbackHoldsShared, isFalse);
    expect(recordedErrors.single, isA<StateError>());

    await committedRead.future;
    await gate.whenIdle();
    expect(changeZones, hasLength(1));
    changeZones.single.run(() {
      expect(gate.holdsExclusive, isFalse);
      expect(gate.holdsShared, isFalse);
    });
    expect(liveSawExclusive, isFalse);
    expect(liveSawShared, isTrue);
    expect(liveUpgradeError, isA<StateError>());
    expect(liveValues, [0, 1]);
  });

  test('换库通知同样清除门权限，收尾回调与诊断回调抛错不影响已提交写入', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final gate = rig.db.gate;
    final changeZones = <Zone>[];
    final bothNotified = Completer<void>();
    final subscription = rig.db.live.changes.listen((change) {
      changeZones.add(change.zone);
      if (changeZones.length == 2) bothNotified.complete();
    });
    addTearDown(subscription.cancel);

    await gate.exclusive(() async {
      rig.db.notifyTables(['tag']);
      rig.db.connectionReplaced();
    });
    await bothNotified.future;
    expect(changeZones, hasLength(2));
    for (final zone in changeZones) {
      zone.run(() {
        expect(gate.holdsExclusive, isFalse);
        expect(gate.holdsShared, isFalse);
      });
    }

    var callbacks = 0;
    final errors = <Object>[];
    rig.db.onCommitted = (_) {
      callbacks++;
      throw StateError('维护回调失败');
    };
    rig.db.onCommitError = (error, _) {
      errors.add(error);
      throw StateError('诊断记录也失败');
    };
    await insertRow(rig.db, 'tag', {
      'id': 'goal-after-notify',
      'name': '已提交的写入',
      'created_at': '2026-12-01T10:00:00',
      'updated_at': '2026-12-01T10:00:00',
    });
    expect(callbacks, 1);
    expect(errors, hasLength(1));
    final rows = await rig.db.rawQuery(
      'SELECT COUNT(*) AS c FROM tag WHERE id = ?',
      ['goal-after-notify'],
    );
    expect((rows.single['c']! as num).toInt(), 1);
  });

  test('停写期间读取继续，写入排队到停写结束之后', () async {
    final gate = DatabaseGate();
    final order = <String>[];
    final entered = Completer<void>();
    final release = Completer<void>();
    final barrier = gate.writeBarrier(() async {
      order.add('barrier-start');
      entered.complete();
      await release.future;
      order.add('barrier-end');
    });
    await entered.future;

    final read = gate.shared(() async {
      order.add('read');
      return 42;
    });
    final write = gate.exclusive(() async => order.add('write'));
    expect(await read, 42);
    expect(order, ['barrier-start', 'read'], reason: '停写不拦读取，写入要等到停写结束');
    expect(gate.idle, isFalse);

    release.complete();
    await barrier;
    await write;
    expect(order, ['barrier-start', 'read', 'barrier-end', 'write']);
    expect(gate.idle, isTrue);
  });

  test('停写区里再读直接执行，独占访问被拒绝', () async {
    final gate = DatabaseGate();
    await gate.writeBarrier(() async {
      expect(gate.holdsWriteBarrier, isTrue);
      expect(gate.holdsExclusive, isFalse);
      expect(gate.holdsShared, isFalse);
      expect(await gate.shared(() async => 1), 1);
      await expectLater(
        gate.exclusive(() async => 2),
        throwsA(isA<StateError>()),
      );
    });
    expect(gate.idle, isTrue);
  });

  test('在途写者结束后才进入停写区，关库等停写结束', () async {
    final gate = DatabaseGate();
    final writerEntered = Completer<void>();
    final releaseWriter = Completer<void>();
    var writerFinished = false;
    final writer = gate.exclusive(() async {
      writerEntered.complete();
      await releaseWriter.future;
      writerFinished = true;
    });
    await writerEntered.future;

    var barrierStarted = false;
    final beforeBarrier = gate.accessCount;
    final barrier = gate.writeBarrier(() async {
      expect(writerFinished, isTrue);
      barrierStarted = true;
    });
    expect(gate.accessCount, beforeBarrier + 1);
    expect(barrierStarted, isFalse, reason: '停写区要等在途写者结束');

    releaseWriter.complete();
    await writer;
    await barrier;
    expect(barrierStarted, isTrue);

    // 停写期间请求关库：等停写区结束才真正关闭。
    final enterAgain = Completer<void>();
    final releaseAgain = Completer<void>();
    var barrierFinished = false;
    final second = gate.writeBarrier(() async {
      enterAgain.complete();
      await releaseAgain.future;
      barrierFinished = true;
    });
    await enterAgain.future;
    var closed = false;
    final beforeClose = gate.accessCount;
    final closing = gate.closeExclusive(() async {
      expect(barrierFinished, isTrue);
      closed = true;
    }, permanent: true);
    expect(gate.accessCount, beforeClose + 1);
    expect(closed, isFalse, reason: '关库要等停写区结束');

    releaseAgain.complete();
    await second;
    await closing;
    expect(closed, isTrue);
  });
}

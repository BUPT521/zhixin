import 'dart:async';

import 'root_zone.dart';

class _GateLease {
  _GateLease(this.gate);

  final DatabaseGate gate;
  bool active = true;
}

/// 数据库访问协调：读共享、写独占，恢复与导出也独占（01 第 7 章）。
///
/// 独占请求一旦排队，新的共享请求就等待，避免恢复期间还有页面在读旧库。
///
/// 同一个调用链里重复获取同一档权限时直接执行，不再次排队：事务回调里再取
/// 独占、独占区里再读一次都会走到这里，没有这层判断就会自己等自己。凭据同时
/// 绑定当前门实例与本次持有期，离开作用域或跨门调用时不再有效。
class DatabaseGate {
  final Object _exclusiveScope = Object();
  final Object _sharedScope = Object();
  final Object _barrierScope = Object();

  int _readers = 0;
  int _readEpoch = 0;
  bool _writerActive = false;
  bool _writerWaiting = false;
  bool _barrierActive = false;
  bool _closed = false;
  final List<Completer<int>> _commitReaders = [];
  final List<Completer<int>> _readWaiters = [];
  final List<Completer<void>> _writeWaiters = [];
  final List<Completer<void>> _barrierWaiters = [];
  final List<Completer<void>> _activeWriteWaiters = [];
  final List<Completer<void>> _idleWaiters = [];
  final List<void Function()> _postExclusiveActions = [];

  /// 已经排上队的访问累计次数；测试用它判断界面在我们等完之后有没有又发起读取。
  int _accessCount = 0;

  /// 是否已经永久关闭并停止接单。
  bool get closed => _closed;

  /// 当前调用是否仍持有这一扇门的独占租约。
  bool get holdsExclusive {
    final lease = Zone.current[_exclusiveScope];
    return lease is _GateLease && identical(lease.gate, this) && lease.active;
  }

  /// 当前调用是否仍持有这一扇门的共享租约。
  bool get holdsShared {
    final lease = Zone.current[_sharedScope];
    return lease is _GateLease && identical(lease.gate, this) && lease.active;
  }

  /// 当前调用是否仍持有这一扇门的停写租约。
  bool get holdsWriteBarrier {
    final lease = Zone.current[_barrierScope];
    return lease is _GateLease && identical(lease.gate, this) && lease.active;
  }

  /// 现在没有读者在跑，也没有写者在执行或排队。
  ///
  /// 页面测试靠这一项等应用自己把排队的读写放完，不再按固定时长反复推进：
  /// 读取与写入都经过这里，队列空下来就说明界面这一轮的访问已经结束。
  bool get idle =>
      _readers == 0 &&
      !_writerActive &&
      !_writerWaiting &&
      !_barrierActive &&
      _barrierWaiters.isEmpty &&
      _commitReaders.isEmpty &&
      _readWaiters.isEmpty &&
      _writeWaiters.isEmpty &&
      _activeWriteWaiters.isEmpty;

  /// 排上队的访问累计次数；[idle] 成立时这一项不再变化才算真的静下来。
  int get accessCount => _accessCount;

  /// 清除当前执行区继承的本门共享与独占权限后再运行 [action]。
  T runWithoutScope<T>(T Function() action) {
    if (Zone.current[_exclusiveScope] == null &&
        Zone.current[_sharedScope] == null &&
        Zone.current[_barrierScope] == null) {
      return action();
    }
    return runZoned(
      action,
      zoneValues: {
        _exclusiveScope: null,
        _sharedScope: null,
        _barrierScope: null,
      },
    );
  }

  /// 安排在最外层独占写锁释放后再执行的收尾动作，执行时不继承门权限。
  void scheduleAfterExclusive(void Function() action) {
    if (_closed) return;
    if (holdsExclusive) {
      _postExclusiveActions.add(action);
      return;
    }
    runWithoutScope(action);
  }

  /// 队列空下来时完成；已经空闲时立即完成。
  ///
  /// 只在测试里使用：生产代码没有等待整库空闲的需求，恢复与导出的互斥由
  /// 独占排队解决。
  Future<void> whenIdle() {
    if (idle) return Future<void>.value();
    final waiter = Completer<void>();
    _idleWaiters.add(waiter);
    return waiter.future;
  }

  /// 队列清空之后放行 [whenIdle] 的等待者；有新的访问在排队时继续等。
  void _completeIdleIfNeeded() {
    if (_idleWaiters.isEmpty || !idle) return;
    final waiters = List<Completer<void>>.of(_idleWaiters);
    _idleWaiters.clear();
    for (final waiter in waiters) {
      waiter.complete();
    }
  }

  /// 共享访问：同一调用链里已经持有共享或独占时直接执行，不重复排队。
  ///
  /// [newReader] 为真时即使已经处在独占区里也登记一个读者：提交收尾发出的
  /// 重读就是这种情况，它要在独占区结束前就排上，让后面的写入等它读完，
  /// 读到的也一定是这次提交之后的数据。重新登记的读者只继承本次共享读权，
  /// 不继承外层独占权限。
  Future<T> shared<T>(Future<T> Function() action, {bool newReader = false}) {
    if (!newReader && (holdsExclusive || holdsWriteBarrier || holdsShared)) {
      return action();
    }
    if (_closed) {
      return Future<T>.error(StateError('数据库连接已关闭'));
    }
    // 后台数据库隔离区经跨 isolate 端口异步回传结果；通过真实调度执行区跑完
    // 读写，既避免测试 FakeAsync 与 tester.runAsync 互等，也保持调用方的错误区。
    return runWithRealAsync(() async {
      final epoch = await _acquireRead(newReader);
      final lease = _GateLease(this);
      try {
        return await runZoned(
          action,
          zoneValues: {
            _sharedScope: lease,
            // 取得新读权后只继承本次共享权限，清除可能携带的独占标记。
            _exclusiveScope: null,
          },
        );
      } finally {
        lease.active = false;
        _releaseRead(epoch);
      }
    });
  }

  Future<T> exclusive<T>(Future<T> Function() action) {
    if (holdsExclusive) {
      return action();
    }
    if (holdsWriteBarrier) {
      // 停写区里再要独占会等自己结束，这里直接报错，避免界面无响应。
      return Future<T>.error(StateError('停写区还没结束，不能发起独占访问'));
    }
    if (_closed) {
      return Future<T>.error(StateError('数据库连接已关闭'));
    }
    if (holdsShared) {
      // 共享区内再要独占会互相等待，这里直接报错，避免界面无响应。
      return Future<T>.error(StateError('共享访问还没结束，不能发起独占访问'));
    }
    return runWithRealAsync(() async {
      await _acquireWrite();
      final lease = _GateLease(this);
      try {
        return await runZoned(action, zoneValues: {_exclusiveScope: lease});
      } finally {
        lease.active = false;
        _releaseWrite();
      }
    });
  }

  /// 停写不停读：等待在途写者结束，期间新的写入与关库排队，读取继续放行。
  ///
  /// 导出这类只读长任务用它取得一致视图，不再用 [exclusive] 把界面读取一起
  /// 挡住；区间内不能再发起独占访问，需要写入的动作放到区间之外。
  Future<T> writeBarrier<T>(Future<T> Function() action) {
    if (holdsExclusive || holdsWriteBarrier) {
      return action();
    }
    if (holdsShared) {
      return Future<T>.error(StateError('共享访问还没结束，不能发起停写'));
    }
    if (_closed) {
      return Future<T>.error(StateError('数据库连接已关闭'));
    }
    return runWithRealAsync(() async {
      await _acquireBarrier();
      final lease = _GateLease(this);
      try {
        return await runZoned(action, zoneValues: {_barrierScope: lease});
      } finally {
        lease.active = false;
        _releaseBarrier();
      }
    });
  }

  Future<void> _acquireBarrier() {
    _accessCount++;
    if (!_writerActive) {
      _barrierActive = true;
      // 先前排队的写者不再拦着新的读者，读者继续按共享访问执行。
      _writerWaiting = false;
      _drainWaiters();
      return Future.value();
    }
    final waiter = Completer<void>();
    _barrierWaiters.add(waiter);
    return waiter.future;
  }

  void _releaseBarrier() {
    _barrierActive = false;
    if (_activeWriteWaiters.isNotEmpty) {
      final nextClose = _activeWriteWaiters.removeAt(0);
      _writerActive = true;
      _writerWaiting = _writeWaiters.isNotEmpty;
      nextClose.complete();
      _completeIdleIfNeeded();
      return;
    }
    _drainWaiters();
    _completeIdleIfNeeded();
  }

  Future<int> _acquireRead(bool newReader) {
    if (_closed) {
      return Future<int>.error(StateError('数据库连接已关闭'));
    }
    _accessCount++;
    if (_canRead()) {
      _readers++;
      return Future.value(_readEpoch);
    }
    final waiter = Completer<int>();
    // 变更流在清除租约后同步通知订阅者，因此不能依赖 holdsExclusive。
    (newReader && _writerActive ? _commitReaders : _readWaiters).add(waiter);
    return waiter.future;
  }

  bool _canRead() =>
      !_closed &&
      !_writerActive &&
      !(_writerWaiting && !_barrierActive) &&
      _activeWriteWaiters.isEmpty;

  void _releaseRead(int epoch) {
    if (epoch != _readEpoch) return;
    if (_readers > 0) _readers--;
    if (_readers > 0) return;
    _drainWaiters();
    _completeIdleIfNeeded();
  }

  Future<void> _acquireWrite() {
    if (_closed) {
      return Future<void>.error(StateError('数据库连接已关闭'));
    }
    _accessCount++;
    if (!_writerActive && !_barrierActive && _readers == 0) {
      _writerActive = true;
      return Future.value();
    }
    // 停写期间排队的写者不拦截新的读者，读取继续执行。
    _writerWaiting = !_barrierActive;
    final waiter = Completer<void>();
    _writeWaiters.add(waiter);
    return waiter.future;
  }

  Future<void> _acquireCloseWrite() {
    _accessCount++;
    if (!_writerActive && !_barrierActive) {
      _writerActive = true;
      return Future.value();
    }
    final waiter = Completer<void>();
    _activeWriteWaiters.add(waiter);
    return waiter.future;
  }

  /// 立即停止接收新请求并拒绝已排队的读写，等待中的活动写者仍会正常收尾。
  void stopAccepting() {
    _closed = true;
    _postExclusiveActions.clear();
    _rejectWaiters();
  }

  /// 关库专用的独占访问：不再等挂起读者，但若已有活动写者正在执行，必须等
  /// 当前活动写者结束再关库。[permanent] 为真时立即停止接收新请求并拒绝已排队
  /// 的等待者，只让正在执行中的事务收尾完成。
  Future<T> closeExclusive<T>(
    Future<T> Function() action, {
    bool permanent = false,
  }) {
    if (permanent) {
      stopAccepting();
    }
    if (holdsExclusive) {
      _readEpoch++;
      _readers = 0;
      return action();
    }
    return runWithRealAsync(() async {
      await _acquireCloseWrite();
      final lease = _GateLease(this);
      try {
        _readEpoch++;
        _readers = 0;
        return await runZoned(action, zoneValues: {_exclusiveScope: lease});
      } finally {
        lease.active = false;
        _readEpoch++;
        _readers = 0;
        _releaseWrite(runPostActions: !permanent && !_closed);
      }
    });
  }

  void _rejectWaiters() {
    _writerWaiting = false;
    _readWaiters.addAll(_commitReaders);
    _commitReaders.clear();
    if (_readWaiters.isNotEmpty) {
      final waiters = List<Completer<int>>.of(_readWaiters);
      _readWaiters.clear();
      for (final waiter in waiters) {
        waiter.completeError(StateError('数据库连接已关闭'));
      }
    }
    if (_writeWaiters.isNotEmpty) {
      final waiters = List<Completer<void>>.of(_writeWaiters);
      _writeWaiters.clear();
      for (final waiter in waiters) {
        waiter.completeError(StateError('数据库连接已关闭'));
      }
    }
    if (_barrierWaiters.isNotEmpty) {
      final waiters = List<Completer<void>>.of(_barrierWaiters);
      _barrierWaiters.clear();
      for (final waiter in waiters) {
        waiter.completeError(StateError('数据库连接已关闭'));
      }
    }
  }

  void _releaseWrite({bool runPostActions = true}) {
    final actions =
        runPostActions && !_closed && _postExclusiveActions.isNotEmpty
        ? List<void Function()>.of(_postExclusiveActions)
        : null;
    _postExclusiveActions.clear();

    if (_activeWriteWaiters.isNotEmpty) {
      // 活动写者已经退场，直接把写权转交给等待关库的流程，不再放行普通排队者。
      final nextClose = _activeWriteWaiters.removeAt(0);
      _writerActive = true;
      _writerWaiting = _writeWaiters.isNotEmpty;
      nextClose.complete();
      if (actions != null) _runPostActions(actions);
      return;
    }

    _writerActive = false;
    _writerWaiting = false;
    if (_closed) {
      _rejectWaiters();
    } else if (_barrierWaiters.isNotEmpty) {
      // 在途写者结束后先把停写区交出去，再放行等待中的读者。
      final next = _barrierWaiters.removeAt(0);
      _barrierActive = true;
      _writerWaiting = false;
      next.complete();
      _drainWaiters();
    } else {
      _drainWaiters();
    }
    if (actions != null) _runPostActions(actions);
    _completeIdleIfNeeded();
  }

  void _runPostActions(List<void Function()> actions) {
    runWithoutScope(() {
      for (final action in actions) {
        action();
      }
    });
  }

  void _drainWaiters() {
    if (_closed ||
        _writerActive ||
        _readers > 0 ||
        _activeWriteWaiters.isNotEmpty) {
      return;
    }
    if (_barrierActive) {
      // 停写期间只放行读者，排队的写者留到停写区结束。
      _grantReads(_readWaiters);
      return;
    }
    if (_commitReaders.isNotEmpty) {
      _writerWaiting = _writeWaiters.isNotEmpty;
      _grantReads(_commitReaders);
      return;
    }
    if (_writeWaiters.isNotEmpty) {
      final waiter = _writeWaiters.removeAt(0);
      _writerActive = true;
      _writerWaiting = _writeWaiters.isNotEmpty;
      waiter.complete();
      return;
    }
    _grantReads(_readWaiters);
  }

  void _grantReads(List<Completer<int>> queue) {
    final waiters = List<Completer<int>>.of(queue);
    queue.clear();
    _readers = waiters.length;
    final epoch = _readEpoch;
    for (final waiter in waiters) {
      waiter.complete(epoch);
    }
  }
}

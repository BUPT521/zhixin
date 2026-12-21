import 'dart:async';

import '../../domain/rules/read_visibility.dart';
import 'schema.dart';

/// 一批已经提交的表变更，带上发出通知时所在的执行区。
///
/// 重读在哪个执行区里跑完决定了它要等谁：正式运行只有一个事件循环，写入与
/// 重读都在同一处排队；页面测试里写入发生在 `tester.runAsync` 的真异步区，
/// 重读如果落进假异步区，就要等下一次 pump 才会推进，而排队中的写入正等着
/// 这次重读结束，两边互等。因此通知带上发出时的执行区，重读回到那里执行。
class TableChange {
  const TableChange(this.tables, this.zone);

  /// 这次提交改到的表。
  final Set<String> tables;

  /// 发出通知时所在的执行区。
  final Zone zone;
}

/// 业务表变更通知：提交成功之后按表名发出一批，订阅中的读取据此重跑。
///
/// 通知只由版本引擎的提交收尾发出（ADR-0014 第 2、3 条）：写入在事务提交之后
/// 才通知，回滚的写入与没有净变化的写入都不通知。整库恢复与清空会换掉连接，
/// [connectionReplaced] 按全部表补发一次，页面因此在换库之后自动重读，不需要
/// 应用根另外通知。
class TableChanges {
  final StreamController<TableChange> _controller =
      StreamController<TableChange>.broadcast();

  bool _closed = false;

  Stream<TableChange> get stream => _controller.stream;

  /// 一批已经提交的表变更。
  void publish(Iterable<String> tables) {
    final changed = {...tables};
    if (changed.isEmpty || _closed) return;
    _controller.add(TableChange(changed, Zone.current));
  }

  /// 全部表都变了：换连接之后调用一次。
  void connectionReplaced() => publish(schemaTableNames());

  /// 关掉通知；重复调用直接返回，页面退出与测试清理都会各调一次。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _controller.close();
  }
}

/// 跟着写入更新的读取：相关表被写入之后重新执行读取，只回填最新一次结果。
///
/// 页面把一次视图需要的读法整体交给 [watch]，而不是逐条查询各订阅一次：
/// 一次提交往往同时改到几张表，整份读法只重跑一次，回填的也一定是同一
/// 时刻的数据。[tables] 是这份读法读到的全部表，通知与它有交集才重读。
///
/// 订阅可以带上一份 [ReadVisibility]：隐藏期间不因表变更发起查询，只记下
/// “已经失效”，重新可见时补读一次，隐藏期间的多批变更合并成这一次。这样切走
/// 的页签不再为别的页面的写入反复读库，切回来看到的仍是最新结果。
///
/// 订阅的第一次读取保留：底栏放行预读时，还没显示的页签先读一遍，第一次切过去
/// 直接是内容而不是骨架；这一次之后，隐藏期间只有失效标记，不再有查询。
class LiveQueries {
  LiveQueries({required this.changes, required this.run});

  /// 表变更通知，来自 [TableChanges.stream]。
  final Stream<TableChange> changes;

  /// 读取的执行方式：跟库的实例经 [DatabaseGate] 的共享访问执行，只读副本
  /// 直接执行。读取与独占区因此不会交叉。
  final Future<T> Function<T>(Future<T> Function() read) run;

  /// 库里正在关闭时为真：不再发起新的重读，避免库关掉之后又被查询重新打开。
  bool muted = false;

  Stream<T> watch<T>({
    required Set<String> tables,
    required Future<T> Function() read,
    ReadVisibility? visible,
  }) {
    return Stream.multi((listener) {
      var closed = false;
      var running = false;
      var pending = false;

      /// 隐藏期间有变更，或订阅建立时本来就隐藏：重新可见时要补读一次。
      /// 整段隐藏期里的多批变更只记这一个标记，重新可见时不为每批各读一次。
      var stale = false;

      /// 订阅是否已经读过一次（不论成败）：预读的这一次保留，之后的隐藏期
      /// 不再发起查询。
      var attempted = false;

      bool shown() => visible?.value ?? true;

      // 一次读取进行中再来的变更只记一次待刷新，等这次读完再补读一轮：
      // 连续写入不会为每一批变更各发一次查询，回填的仍是最新一次结果。
      Future<void> refresh() async {
        if (muted || closed) return;
        // 隐藏期间不因变更发起查询：只记失效，重新可见时由显示状态的回调
        // 补读。订阅的第一次读取（预读）仍然执行。
        if (!shown() && attempted) {
          stale = true;
          return;
        }
        if (running) {
          pending = true;
          return;
        }
        running = true;
        try {
          do {
            pending = false;
            final T value;
            try {
              value = await run(read);
              attempted = true;
            } catch (error, stack) {
              attempted = true;
              // 首次预读失败也要留到重新可见时再试一次，不能停在失败的页面。
              if (!shown()) stale = true;
              if (!closed) listener.addError(error, stack);
              return;
            }
            if (closed) return;
            listener.add(value);
          } while (pending && !muted && !closed && shown());
        } finally {
          running = false;
          // 读的时候页面被切走：剩下的补读不能继续，记成失效等重新可见。
          if (pending && !closed && !muted) {
            pending = false;
            stale = true;
          }
        }
      }

      void onVisibilityChanged() {
        if (closed || !shown() || !stale) return;
        stale = false;
        unawaited(refresh());
      }

      final subscription = changes.listen((change) {
        if (!change.tables.any(tables.contains)) return;
        change.zone.run(() => unawaited(refresh()));
      });
      visible?.addListener(onVisibilityChanged);
      listener.onCancel = () {
        closed = true;
        visible?.removeListener(onVisibilityChanged);
        return subscription.cancel();
      };
      unawaited(refresh());
    }, isBroadcast: false);
  }
}

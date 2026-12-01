import 'dart:async';

/// 保留当前执行区的错误边界与局部变量，但把微任务和定时器调度切回根执行区。
///
/// 组件测试的 `FakeAsync` 会在测试进入 `tester.runAsync` 或退出组件树时停止
/// 推进自己的微任务队列；后台数据库隔离区经端口异步回传结果时，如果续体排进
/// `FakeAsync`，就会与 `tester.runAsync` 里的独占写入或 `tearDown` 关库互相
/// 卡死。这里通过派生子区只改写调度入口，保持错误区不变，避免异常跨错误区
/// 无法传回调用方的 `try/catch` 或测试断言。
Future<T> runWithRealAsync<T>(Future<T> Function() action) {
  final zone = Zone.current.fork(
    specification: ZoneSpecification(
      scheduleMicrotask: (self, parent, target, f) =>
          Zone.root.scheduleMicrotask(() => target.runGuarded(f)),
      createTimer: (self, parent, target, duration, f) =>
          Zone.root.createTimer(duration, () => target.runGuarded(f)),
      createPeriodicTimer: (self, parent, target, period, f) =>
          Zone.root.createPeriodicTimer(
            period,
            (timer) => target.runUnaryGuarded(f, timer),
          ),
    ),
  );
  return zone.run(action);
}

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../design/motion.dart';

/// 订阅跟随写入更新的读取（ADR-0014）。
///
/// 页面把一次视图需要的读法交给服务，服务返回一条流；数据到达就重建，写入
/// 之后的重新读取、过期结果丢弃与换库之后的重读都由数据层完成，页面不再在
/// 写入之后自己重读。出错时保留已经显示的结果并把错误交给 [onError]，页面
/// 自己给出提示与重试，这里不替换页面搭好的骨架与页头。
///
/// 换筛选、换周或换页签时页面会给出另一条流，这里退订旧的、订阅新的；
/// 上一份结果留到新结果到达，界面因此不会闪一下。
class LiveView<T> extends StatefulWidget {
  const LiveView({
    super.key,
    required this.stream,
    required this.builder,
    this.onError,
    this.onData,
    this.initial,
  });

  /// 跟随写入更新的读取；为空时只显示 [builder] 的空状态。
  final Stream<T>? stream;

  /// 进入页面前已经读到的第一份结果：二级界面的预读结果放在这里，首帧就有
  /// 内容，不再先摆一段骨架；订阅的第一次结果随后照常覆盖它。
  final T? initial;

  /// 数据、首读中的状态与重建；`data` 在第一次结果到达之前为空。
  final Widget Function(BuildContext context, T? data, bool loading) builder;

  /// 读取失败：页面据此提示一次，已经显示的内容保持不变；给了它就不再另外
  /// 叠一层失败提示。
  final void Function(Object error, StackTrace stack)? onError;

  /// 每次结果到达之后调用；分页合并这类界面状态从这里更新。
  final void Function(T data)? onData;

  @override
  State<LiveView<T>> createState() => _LiveViewState<T>();
}

class _LiveViewState<T> extends State<LiveView<T>> {
  StreamSubscription<T>? _subscription;
  T? _data;
  bool _received = false;
  bool _streamReceived = false;
  bool _preserveOnError = false;
  bool _failed = false;

  /// 结果序号：两次结果之间又来了新的，前一次就不再回填。
  int _latest = 0;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _data = widget.initial;
    _received = widget.initial != null;
    _subscribe(preserveOnError: _data != null);
  }

  @override
  void didUpdateWidget(covariant LiveView<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.stream, widget.stream)) {
      _subscribe(preserveOnError: false);
    }
  }

  void _subscribe({required bool preserveOnError}) {
    final generation = ++_generation;
    final previous = _subscription;
    _subscription = null;
    if (previous != null) unawaited(previous.cancel());
    final stream = widget.stream;
    _failed = false;
    _streamReceived = false;
    _preserveOnError = preserveOnError;
    if (stream == null) {
      _data = widget.initial;
      _received = _data != null;
      return;
    }
    _subscription = stream.listen(
      (data) async {
        if (!mounted || generation != _generation) return;
        final request = ++_latest;
        // 读取可以立刻发起，回填要等切栏、返回与推入动画结束（ADR-0007）。
        await context.afterTransition();
        if (!mounted || generation != _generation || request != _latest) return;
        setState(() {
          _failed = false;
          _streamReceived = true;
          _data = data;
          _received = true;
        });
        widget.onData?.call(data);
      },
      onError: (Object error, StackTrace stack) {
        if (!mounted || generation != _generation) return;
        _latest++;
        // 换流之后新数据没到就失败，丢掉上一份结果，不能假装新筛选已经有内容；
        // 有预读初值或重试同一视图时保留当前仍然有效的结果。
        if (!_streamReceived) {
          setState(() {
            _failed = true;
            if (!_preserveOnError) {
              _received = false;
              _data = null;
            }
          });
        }
        widget.onError?.call(error, stack);
      },
    );
  }

  @override
  void dispose() {
    _generation++;
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) unawaited(subscription.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.builder(
      context,
      _data,
      !_received && widget.stream != null,
    );
    // 页面已经通过 [LiveView.onError] 提示失败时保持它搭好的骨架与页头，避免
    // 同一次失败出现两处说明。没有页面级提示时补一个就地的重试入口。
    if (!_failed || widget.onError != null) return content;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        content,
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Center(
            child: Semantics(
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (!_failed) return;
                  setState(() => _subscribe(preserveOnError: _data != null));
                },
                child: const PressFeedback.dim(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('读取失败，点此重试'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

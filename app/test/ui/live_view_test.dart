import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/live_view.dart';

void main() {
  testWidgets('首次读取失败可重新订阅，切到空流清除旧内容', (tester) async {
    var tries = 0;
    final stream = Stream<int>.multi((s) {
      if (++tries == 1) {
        s.addError('失败');
      } else {
        s.add(42);
      }
    });
    Widget view(Stream<int>? source) => Directionality(
      textDirection: TextDirection.ltr,
      child: LiveView<int>(
        stream: source,
        builder: (_, data, loading) => Text(loading ? '等待读取' : '${data ?? 0}'),
      ),
    );
    await tester.pumpWidget(view(stream));
    await tester.pumpAndSettle();
    await tester.tap(find.text('读取失败，点此重试'));
    await tester.pumpAndSettle();
    expect(find.text('42'), findsOneWidget);
    await tester.pumpWidget(view(null));
    expect(find.text('0'), findsOneWidget);
  });

  testWidgets('切流后旧结果即使已在等待动画结束也不再回填', (tester) async {
    final first = StreamController<int>(sync: true);
    final second = StreamController<int>(sync: true);
    addTearDown(first.close);
    addTearDown(second.close);
    final received = <int>[];
    final errors = <Object>[];
    Widget view(Stream<int>? stream) => LiveView<int>(
      stream: stream,
      builder: (_, data, loading) => const SizedBox(),
      onData: received.add,
      onError: (error, _) => errors.add(error),
    );
    await tester.pumpWidget(view(first.stream));
    first.add(1);
    await tester.pumpWidget(view(second.stream));
    second.add(2);
    await tester.pump();
    second.add(3);
    await tester.pumpWidget(view(null));
    second.addError('旧错误');
    await tester.pump();
    expect(received, [2]);
    expect(errors, isEmpty);
  });

  testWidgets('切流后新流首读失败给出可重试状态，不继续显示上一份内容', (tester) async {
    final first = StreamController<int>(sync: true);
    addTearDown(first.close);
    var tries = 0;
    final second = Stream<int>.multi((s) {
      if (++tries == 1) {
        s.addError('失败');
      } else {
        s.add(7);
      }
    });
    Widget view(Stream<int>? stream) => Directionality(
      textDirection: TextDirection.ltr,
      child: LiveView<int>(
        stream: stream,
        builder: (_, data, loading) => Text(loading ? '等待读取' : '${data ?? 0}'),
      ),
    );
    await tester.pumpWidget(view(first.stream));
    first.add(1);
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);

    await tester.pumpWidget(view(second));
    await tester.pumpAndSettle();
    expect(find.text('1'), findsNothing);
    await tester.tap(find.text('读取失败，点此重试'));
    await tester.pumpAndSettle();
    expect(find.text('7'), findsOneWidget);
  });

  testWidgets('页面给了 onError 时失败不替换骨架与页头，也不重复提示', (tester) async {
    final errors = <Object>[];
    final stream = Stream<int>.multi((s) => s.addError('失败'));
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            const Text('页面头部'),
            Expanded(
              child: LiveView<int>(
                stream: stream,
                onError: (error, _) => errors.add(error),
                builder: (_, data, loading) =>
                    Text(loading ? '等待读取' : '${data ?? 0}'),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('页面头部'), findsOneWidget, reason: '页头仍然在');
    expect(find.text('等待读取'), findsOneWidget, reason: '首读失败的骨架保留');
    expect(find.text('读取失败，点此重试'), findsNothing, reason: '提示交给页面自己给一次');
    expect(errors, hasLength(1));
  });

  testWidgets('有 initial 初值时首次订阅失败仍保留预读内容，重试失败也保留', (tester) async {
    var tries = 0;
    final stream = Stream<int>.multi((s) {
      if (++tries <= 2) {
        s.addError('失败 $tries');
      } else {
        s.add(99);
      }
    });
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: LiveView<int>(
          stream: stream,
          initial: 10,
          builder: (_, data, loading) =>
              Text(loading ? '等待读取' : '${data ?? 0}'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('10'), findsOneWidget, reason: '保留预读初值');
    await tester.tap(find.text('读取失败，点此重试'));
    await tester.pumpAndSettle();
    expect(find.text('10'), findsOneWidget, reason: '原地重试失败仍保留有效内容');
    await tester.tap(find.text('读取失败，点此重试'));
    await tester.pumpAndSettle();
    expect(find.text('99'), findsOneWidget);
  });
}

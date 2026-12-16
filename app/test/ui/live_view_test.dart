import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/live_view.dart';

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
}

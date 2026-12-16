import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/live_view.dart';

void main() {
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
}

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_search_controller.dart';

void main() {
  final messages = [
    for (final id in ['1', '2', '3'])
      ChatMessage(
        id: id,
        conversationId: 'discussion',
        role: MessageRole.user,
        content: id == '1' ? '概率' : '条件概率',
      ),
  ];
  late List<Completer<List<ChatMessage>>> reads;
  late DiscussionSearch search;
  late int reveals;
  late int loads;

  setUp(() {
    reads = [];
    reveals = loads = 0;
    search = DiscussionSearch(
      input: TextEditingController(),
      focus: FocusNode(),
      onChanged: () {},
      onReveal: () => reveals++,
      isMounted: () => true,
      conversationId: () => 'discussion',
      loadMessages: (_) {
        final read = Completer<List<ChatMessage>>();
        reads.add(read);
        return read.future;
      },
      describeError: (_, _) => '读取失败',
      onMessagesLoaded: (_) => loads++,
    );
  });
  tearDown(() => search.dispose());

  testWidgets('连续输入只读取一次，按最后的查询定位，移动光标保留当前命中', (tester) async {
    search.openBar(older: const [], offset: 0);
    search.input.text = '概率';
    search.input.text = '条件';
    search.input.text = '条件概率';
    expect(reads, hasLength(1));
    reads.single.complete(messages);
    await tester.pump();
    expect(loads, 1);
    expect(reveals, 1);
    expect(search.highlightedId, '2');
    search.step(1);
    search.input.selection = const TextSelection.collapsed(offset: 1);
    expect(search.highlightedId, '3');
    expect(reveals, 2);
    search.close();
  });

  testWidgets('关闭后重开隔离旧读取，失败后可以重新查询', (tester) async {
    search.openBar(older: const [], offset: 0);
    search.input.text = '概率';
    search.close();
    search.openBar(older: const [], offset: 0);
    search.input.text = '概率';
    expect(reads, hasLength(2));
    reads.first.complete(messages);
    await tester.pump();
    expect(loads, 0);
    search.input.text = '条件';
    expect(reads, hasLength(2));
    reads.last.completeError(StateError('读取失败'));
    await tester.pump();
    expect(search.failure, isNotNull);
    search.retry();
    expect(reads, hasLength(3));
    reads.last.complete(messages);
    await tester.pump();
    expect(loads, 1);
    expect(search.highlightedId, '2');
    search.close();
  });
}

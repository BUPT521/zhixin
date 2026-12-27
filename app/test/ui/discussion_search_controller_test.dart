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
  late DiscussionSearch search;
  late int reveals;

  setUp(() {
    reveals = 0;
    search = DiscussionSearch(
      input: TextEditingController(),
      focus: FocusNode(),
      onChanged: () {},
      onReveal: () => reveals++,
      isMounted: () => true,
    );
  });
  tearDown(() => search.dispose());

  testWidgets('连续输入按最后的查询定位，移动光标与同步新增都保留当前命中', (tester) async {
    search.openBar(offset: 0);
    expect(search.needsHistory, isFalse);
    search.input.text = '概率';
    search.input.text = '条件';
    search.input.text = '条件概率';
    expect(search.needsHistory, isTrue);
    search.refresh(messages);
    expect(reveals, 1);
    expect(search.highlightedId, '2');
    search.step(1);
    search.input.selection = const TextSelection.collapsed(offset: 1);
    search.refresh(messages.skip(1).toList());
    expect(search.highlightedId, '3');
    expect(reveals, 2);
    search.close();
  });

  testWidgets('补全关键词和键盘提交都留在当前原句，删字后能再次找到先前排除的记录', (tester) async {
    search.openBar(offset: 0);
    search.input.text = '概率';
    search.refresh(messages);
    search.step(-1);
    expect(search.highlightedId, '3');
    search.input.text = '条件概率';
    expect(search.hits.map((m) => m.id), ['2', '3']);
    expect(search.highlightedId, '3');
    final before = search.hits;
    search.run(search.input.text);
    expect(search.hits, same(before));
    expect(search.highlightedId, '3');
    search.input.text = '概率';
    expect(search.hits.map((m) => m.id), ['1', '2', '3']);
    search.close();
  });

  testWidgets('更改从学习库带来的词时可以接着查原本不符合词边界的消息', (tester) async {
    final history = [
      for (final text in ['unit 1', 'unit 2', 'units'])
        ChatMessage(
          id: text,
          conversationId: 'discussion',
          role: MessageRole.user,
          content: text,
        ),
    ];
    search.openAt(history, 'unit', 'unit 2');
    expect(search.hits, hasLength(2));
    search.run('unit');
    expect(search.highlightedId, 'unit 2');
    search.input.text = 'units';
    expect(search.highlightedId, 'units');
    search.close();
  });

  testWidgets('关闭和清空后不保留历史，读取失败后可以重新查询', (tester) async {
    search.openBar(offset: 120);
    search.input.text = '概率';
    expect(search.close(), 120);
    search.refresh(messages);
    expect(search.needsHistory, isFalse);
    expect(search.allMessages, isEmpty);
    search.openBar(offset: 0);
    search.input.text = '条件';
    search.fail('读取失败');
    expect(search.failure, isNotNull);
    expect(search.needsHistory, isFalse);
    search.retry();
    expect(search.loading, isTrue);
    search.refresh(messages);
    expect(search.highlightedId, '2');
    search.input.clear();
    expect(search.needsHistory, isFalse);
    expect(search.allMessages, isEmpty);
    expect(search.hits, isEmpty);
    search.close();
  });
}

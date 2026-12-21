import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/drift/tables.dart' show syncedTableNames;
import 'package:zhixin/domain/models/zhixin_link.dart';

void main() {
  test('站内链接按 zhixin://<表名>/<主键> 生成与解析，消息片段只用于讨论', () {
    final conversation = ZhixinLink.conversation(
      '0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b',
      messageId: '0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5c',
    );
    expect(
      conversation.uri,
      'zhixin://conversation/0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b'
      '#0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5c',
    );
    expect(ZhixinLink.tryParse(conversation.uri), conversation);
    expect(ZhixinLink.parse(conversation.uri).toString(), conversation.uri);

    final question = ZhixinLink.of(ZhixinLinkKind.question, 'q-1');
    expect(question.uri, 'zhixin://question/q-1');
    expect(question.conversationId, isNull);
    expect(question.conversationMessageId, isNull);

    final plainConversation = ZhixinLink.conversation('conv-1');
    expect(plainConversation.conversationId, 'conv-1');
    expect(plainConversation.conversationMessageId, isNull);
    expect(plainConversation.messageId, isNull);

    final page = ZhixinLink.of(ZhixinLinkKind.materialPage, 'page-3');
    expect(page.uri, 'zhixin://material_page/page-3');
  });

  test('链接值相等按类型、主键与消息片段比较，哈希一致', () {
    const a = ZhixinLink(kind: ZhixinLinkKind.memory, id: 'm-1');
    final b = ZhixinLink.of(ZhixinLinkKind.memory, 'm-1');
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a == ZhixinLink.conversation('m-1'), isFalse);
    expect(
      a ==
          const ZhixinLink(
            kind: ZhixinLinkKind.memory,
            id: 'm-1',
            messageId: 'x',
          ),
      isFalse,
    );
  });

  test('不是知新链接的文本一律解析为空，非空解析抛 FormatException', () {
    for (final raw in <String?>[null, '']) {
      expect(ZhixinLink.tryParse(raw), isNull);
    }
    const invalid = [
      'https://conversation/conv-1',
      'zhixin://unknown/conv-1',
      'zhixin://conversation/',
      'zhixin://conversation/conv-1/extra',
      'zhixin://conversation/conv-1?from=1',
      'zhixin://conversation:80/conv-1',
      'zhixin://conversation/conv-1#',
      'not a link',
    ];
    for (final raw in invalid) {
      expect(ZhixinLink.tryParse(raw), isNull, reason: '$raw 不应被当作站内链接');
      expect(() => ZhixinLink.parse(raw), throwsFormatException);
    }
  });

  test('主键与消息片段带分隔符或空白时拒绝生成', () {
    expect(
      () => ZhixinLink.of(ZhixinLinkKind.question, ''),
      throwsFormatException,
    );
    for (final bad in ['a/b', 'a#b', 'a?b', 'a b']) {
      expect(
        () => ZhixinLink.of(ZhixinLinkKind.question, bad),
        throwsFormatException,
      );
      expect(
        () => ZhixinLink.conversation('conv-1', messageId: bad),
        throwsFormatException,
      );
    }
  });

  test('可链接的九种目标与十一张同步表的表名对应', () {
    expect({
      for (final kind in ZhixinLinkKind.values) kind.value,
    }, syncedTableNames.toSet().difference({'setting', 'link'}));
    for (final kind in ZhixinLinkKind.values) {
      expect(ZhixinLinkKind.fromValue(kind.value), kind);
    }
    expect(ZhixinLinkKind.fromValue('record'), isNull);
  });
}

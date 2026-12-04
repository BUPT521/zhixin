import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/attempt_mapping.dart';
import 'package:zhixin/domain/models/question.dart';

void main() {
  test('作答字段映射共用一份：未判断、未声明与提示解码都保留', () {
    final attempt = attemptFromFields(
      id: 'attempt-1',
      conversationId: 'conv-1',
      helpJson: HelpEntry.encodeList(const [
        HelpEntry(kind: 'hint', content: '先看定义', at: null),
      ]),
      independent: null,
      submittedAt: '2026-11-10T09:00:00',
      createdAt: '2026-11-09T09:00:00',
    );

    expect(attempt.helps.single.content, '先看定义');
    expect(attempt.isCorrect, isNull);
    expect(attempt.independent, isNull);
    expect(attempt.submitted, isTrue);
    expect(attempt.delayed, isFalse);
    expect(attempt.selfResult, '辅助完成（应用内帮助）');
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/coded_enum.dart';
import 'package:zhixin/domain/rules/notices.dart';

/// 可按值读回的枚举都走同一套断言：值唯一、往返一致、未知值回落 unknown。
void expectRoundTrip<T extends CodedEnum>({
  required List<T> values,
  required T unknown,
  required T Function(String?) fromValue,
}) {
  expect(
    values.map((value) => value.value).toSet(),
    hasLength(values.length),
    reason: '每个枚举值只能出现一次',
  );
  for (final value in values) {
    expect(fromValue(value.value), value, reason: '${value.value} 应读回同一个枚举');
    expect(value.label, isNotEmpty, reason: '${value.value} 要有界面说法');
  }
  expect(fromValue(null), unknown, reason: '空值回落到未知值');
  expect(fromValue('not-a-value'), unknown, reason: '认不出的值回落到未知值');
}

void main() {
  test('事项状态与题目四档掌握度枚举未知值回落到未知', () {
    expectRoundTrip(
      values: PlanItemStatus.values,
      unknown: PlanItemStatus.unknown,
      fromValue: PlanItemStatus.fromValue,
    );
    expectRoundTrip(
      values: QuestionMastery.values,
      unknown: QuestionMastery.unknown,
      fromValue: QuestionMastery.fromValue,
    );
  });

  test('材料、消息与作答结论枚举各自回落到未知值', () {
    expectRoundTrip(
      values: MaterialSourceKind.values,
      unknown: MaterialSourceKind.unknown,
      fromValue: MaterialSourceKind.fromValue,
    );
    expectRoundTrip(
      values: MessageRole.values,
      unknown: MessageRole.unknown,
      fromValue: MessageRole.fromValue,
    );
    expectRoundTrip(
      values: AttemptModelResult.values,
      unknown: AttemptModelResult.unknown,
      fromValue: AttemptModelResult.fromValue,
    );
    expectRoundTrip(
      values: EvidenceKind.values,
      unknown: EvidenceKind.unknown,
      fromValue: EvidenceKind.fromValue,
    );
  });

  test('材料来源读旧值 manual 按笔记处理，写端仍只写 note', () {
    // 清单 B17：42 的 manual 不再写入，读取端遇到它按 note 处理。
    expect(MaterialSourceKind.manual.value, 'note');
    expect(MaterialSourceKind.manual.label, '笔记');
    expect(MaterialSourceKind.fromValue('note'), MaterialSourceKind.manual);
    expect(MaterialSourceKind.fromValue('manual'), MaterialSourceKind.unknown);
    expect(MaterialSourceKind.fromValue(null), MaterialSourceKind.unknown);
    expect(MaterialSourceKind.fromValue('pdf'), MaterialSourceKind.pdf);
  });

  test('材料来源与待办状态的未知取值按普通文档与待办兜底（A2）', () {
    expect(MaterialSourceKind.fromValue('future'), MaterialSourceKind.unknown);
    expect(MaterialSourceKind.unknown.label, '普通文档');
    expect(PlanItemStatus.fromValue('future'), PlanItemStatus.unknown);
    expect(PlanItemStatus.unknown.label, '待办');
    expect(PlanItemStatus.unknown.open, isFalse, reason: '读不到的状态按待办显示，但不能勾选完成');
  });

  test('提示状态按值往返，认不出的值返回空', () {
    for (final notice in Notice.values) {
      expect(noticeFromValue(notice.value), notice);
      expect(notice.label, isNotEmpty);
    }
    expect(noticeFromValue('not-a-value'), isNull);
    expect(noticeFromValue(null), isNull);
  });

  test('事项 open 语义保持一致', () {
    expect(PlanItemStatus.todo.open, isTrue);
    expect(PlanItemStatus.done.open, isFalse);
    expect(PlanItemStatus.unknown.open, isFalse);
  });
}

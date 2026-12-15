import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/memory.dart';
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
  test('目标、事项、题目掌握度与学习时长模式枚举未知值回落到未知', () {
    expectRoundTrip(
      values: LearningGoalStatus.values,
      unknown: LearningGoalStatus.unknown,
      fromValue: LearningGoalStatus.fromValue,
    );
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
    expectRoundTrip(
      values: StudyLogMode.values,
      unknown: StudyLogMode.unknown,
      fromValue: StudyLogMode.fromValue,
    );
  });

  test('材料、消息、作答结论与记忆来源枚举各自回落到未知值', () {
    expectRoundTrip(
      values: MaterialSourceKind.values,
      unknown: MaterialSourceKind.unknown,
      fromValue: MaterialSourceKind.fromValue,
    );
    expectRoundTrip(
      values: MaterialParseStatus.values,
      unknown: MaterialParseStatus.unknown,
      fromValue: MaterialParseStatus.fromValue,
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
      values: MemorySourceKind.values,
      unknown: MemorySourceKind.unknown,
      fromValue: MemorySourceKind.fromValue,
    );
    expectRoundTrip(
      values: EvidenceKind.values,
      unknown: EvidenceKind.unknown,
      fromValue: EvidenceKind.fromValue,
    );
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
    expect(PlanItemStatus.doing.open, isTrue);
    expect(PlanItemStatus.done.open, isFalse);
    expect(PlanItemStatus.unknown.open, isFalse);
  });
}

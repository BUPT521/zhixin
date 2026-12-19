import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/drift/tables.dart'
    show
        attemptModelResults,
        checkValueSets,
        learningGoalStatuses,
        materialParseStatuses,
        materialSourceKinds,
        memorySourceKinds,
        messageHelpKinds,
        messageRoles,
        planItemStatuses,
        questionMasteries,
        studyLogModes;
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';

/// 列取值集合只有一份：`tables.dart` 的 [checkValueSets]。
void main() {
  late Map<String, Map<String, List<String>>> actual;

  setUpAll(() async {
    final db = AppDatabase.memory();
    try {
      final rows = await db
          .customSelect(
            "SELECT name, sql FROM sqlite_master "
            "WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
          )
          .get();
      actual = {
        for (final row in rows)
          row.read<String>('name'): _checkValueSets(row.read<String>('sql')),
      };
    } finally {
      await db.close();
    }
  });

  test('每张表的 CHECK 值集合与 tables.dart 逐列相同', () {
    final found = <String>{};
    for (final table in actual.entries) {
      for (final column in table.value.entries) {
        final key = '${table.key}.${column.key}';
        expect(
          checkValueSets[key],
          column.value,
          reason: '$key 的 CHECK 取值与 checkValueSets 不一致',
        );
        found.add(key);
      }
    }
    expect(
      found,
      checkValueSets.keys.toSet(),
      reason: '有字符串值集合没有登记到 checkValueSets',
    );
  });

  test('有对应枚举的取值集合与枚举值相同', () {
    final enumSets = <String, List<String>>{
      'learning_goal.status': _enumValues<LearningGoalStatus>(
        LearningGoalStatus.values,
        (value) => value.value,
      ),
      'material.source_kind': _enumValues<MaterialSourceKind>(
        MaterialSourceKind.values,
        (value) => value.value,
      ),
      'material.parse_status': _enumValues<MaterialParseStatus>(
        MaterialParseStatus.values,
        (value) => value.value,
      ),
      'question.mastery': _enumValues<QuestionMastery>(
        QuestionMastery.values,
        (value) => value.value,
      ),
      'attempt.model_result': _enumValues<AttemptModelResult>(
        AttemptModelResult.values,
        (value) => value.value,
      ),
      'message.role': _enumValues<MessageRole>(
        MessageRole.values,
        (value) => value.value,
      ),
      'message.help_kind': _enumValues<MessageHelpKind>(
        MessageHelpKind.values,
        (value) => value.value,
      ),
      'plan_item.status': _enumValues<PlanItemStatus>(
        PlanItemStatus.values,
        (value) => value.value,
      ),
      'study_log.mode': _enumValues<StudyLogMode>(
        StudyLogMode.values,
        (value) => value.value,
      ),
      'memory.source_kind': _enumValues<MemorySourceKind>(
        MemorySourceKind.values,
        (value) => value.value,
      ),
    };
    for (final entry in enumSets.entries) {
      expect(
        checkValueSets[entry.key],
        entry.value,
        reason: '${entry.key} 的常量与枚举取值不一致，改枚举时同步改 tables.dart',
      );
    }
    expect(learningGoalStatuses, ['active', 'paused', 'done']);
    expect(materialSourceKinds, [
      'pdf',
      'docx',
      'pptx',
      'markdown',
      'text',
      'image',
      'manual',
    ]);
    expect(materialParseStatuses, ['pending', 'ready', 'failed']);
    expect(questionMasteries, ['unmastered', 'vague', 'basic', 'mastered']);
    expect(attemptModelResults, ['correct', 'partial', 'wrong', 'uncertain']);
    expect(messageRoles, ['user', 'assistant']);
    expect(messageHelpKinds, ['hint', 'explain', 'check', 'grade']);
    expect(planItemStatuses, ['todo', 'doing', 'done', 'deferred']);
    expect(studyLogModes, ['active', 'focus', 'manual']);
    expect(memorySourceKinds, [
      'user',
      'conversation',
      'question',
      'attempt',
      'manual',
    ]);
  });
}

List<String> _enumValues<T>(Iterable<T> values, String Function(T) valueOf) => [
  for (final value in values)
    if (valueOf(value).isNotEmpty) valueOf(value),
];

Map<String, List<String>> _checkValueSets(String sql) {
  final pattern = RegExp(r'CHECK\("(\w+)" IN \(([^)]*)\)\)');
  final sets = <String, List<String>>{};
  for (final match in pattern.allMatches(sql)) {
    final values = RegExp(r"'([^']*)'")
        .allMatches(match.group(2)!)
        .map((value) => value.group(1)!)
        .toList();
    if (values.isEmpty) continue;
    sets[match.group(1)!] = values;
  }
  return sets;
}

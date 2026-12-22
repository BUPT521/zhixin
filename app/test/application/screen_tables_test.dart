import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/screen_tables.dart';
import 'package:zhixin/data/db/drift/app_database.dart';

void main() {
  test('每一屏订阅的表名都对应真实的表，写错名字会让那一屏写入后静默不重读', () {
    final database = AppDatabase.memory();
    addTearDown(database.close);
    final tableNames = database.allTables
        .map((table) => table.actualTableName)
        .toSet();

    final screens = <String, Set<String>>{
      '首页': ScreenTables.home,
      '对话工作区': ScreenTables.conversation,
      '题目详情': ScreenTables.question,
      '讨论与学习记录': ScreenTables.records,
      '材料列表': ScreenTables.materialList,
      '材料详情': ScreenTables.materialPages,
      '记忆页': ScreenTables.memoryPage,
      '设置页': ScreenTables.settings,
      '待办列表': ScreenTables.planItems,
      '统计页': ScreenTables.studyStats,
    };

    for (final screen in screens.entries) {
      expect(screen.value, isNotEmpty, reason: '${screen.key}至少要订阅一张表');
      expect(
        screen.value.difference(tableNames),
        isEmpty,
        reason: '${screen.key}订阅了库里不存在的表',
      );
    }
  });
}

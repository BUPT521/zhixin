import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/shared/goal_picker.dart';

/// 归属名称与标签只从 `goal_picker.dart` 取，各处对同一门标签的写法一致。
void main() {
  const goals = [LearningGoal(id: 'g1', title: '概率论期末')];

  test('没有归属、正常标签与已删除各有统一说法', () {
    expect(goalNameOf(goals, null), '无归属');
    expect(goalNameOf(goals, 'g1'), '概率论期末');
    expect(goalNameOf(goals, 'g2'), '标签已删除');
  });

  test('标签只在正常标签前加“标签：”，已删除不重复写', () {
    expect(goalTagLabel(goals, null), '无归属');
    expect(goalTagLabel(goals, 'g1'), '标签：概率论期末');
    expect(goalTagLabel(goals, 'g2'), '标签已删除');
  });
}

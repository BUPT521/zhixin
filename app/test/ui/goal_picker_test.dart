import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/shared/goal_picker.dart';

/// 归属名称与标签只从 `goal_picker.dart` 取，各处对同一个目标的写法一致。
void main() {
  const goals = [LearningGoal(id: 'g1', title: '概率论期末')];

  test('没有归属、正常目标与已删除各有统一说法', () {
    expect(goalNameOf(goals, null), '无归属');
    expect(goalNameOf(goals, 'g1'), '概率论期末');
    expect(goalNameOf(goals, 'g2'), '目标已删除');
  });

  test('标签只在正常目标前加“目标：”，已删除不重复写', () {
    expect(goalTagLabel(goals, null), '无归属');
    expect(goalTagLabel(goals, 'g1'), '目标：概率论期末');
    expect(goalTagLabel(goals, 'g2'), '目标已删除');
  });
}

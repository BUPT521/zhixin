import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/platform/app_info.dart';

/// 版本串只做一件事：把应用版本、提交编号与工作区状态拼成界面上的那一串。
///
/// 编号为空时不接中点，避免出现 `0.5.0-dev+6·`；工作区状态只在有编号时才有意义。
void main() {
  test('没有提交编号时就是应用版本', () {
    expect(formatVersionLabel('0.5.0-dev+6', '', false), '0.5.0-dev+6');
    expect(formatVersionLabel('0.5.0-dev+6', '', true), '0.5.0-dev+6');
  });

  test('有提交编号时用中点接在版本号后面', () {
    expect(
      formatVersionLabel('0.5.0-dev+6', '393ff0f', false),
      '0.5.0-dev+6·393ff0f',
    );
  });

  test('工作区有未提交改动时加 -dirty', () {
    expect(
      formatVersionLabel('0.5.0-dev+6', '393ff0f', true),
      '0.5.0-dev+6·393ff0f-dirty',
    );
    expect(
      formatVersionLabel('0.5.0+6', '393ff0f', true),
      '0.5.0+6·393ff0f-dirty',
    );
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/prompt_text.dart';
import 'package:zhixin/domain/rules/builtin_personas.dart';

void main() {
  test('提示词资源覆盖系统提示、模式与请求文本', () {
    final text = PromptText.instance;
    for (final key in [
      'system.intro',
      'system.rule.grounded',
      'system.memories',
      'mode.chat',
      'mode.hint',
      'mode.grade',
      'tool.search_memories',
      'tool.update_memory',
      'tool.propose_questions',
      'tool.grade_attempt',
      'tool.get_attempts',
      'tool.propose_citations',
      'tool.read_material_page',
      'tool.search_sources',
    ]) {
      expect(text[key], isNotEmpty, reason: '缺少段落：$key');
    }
  });

  test('占位符替换不把替换值里的花括号当成占位符', () {
    final text = PromptText.instance;
    expect(
      text.format('system.time', {'time': '2026-11-16 {{clock}}'}),
      '当前时间：2026-11-16 {{clock}}',
    );
  });

  test('普通回答不再设固定句数上限，默认人格采用温和讲题语气', () {
    final text = PromptText.instance;
    final lengthRule = text['system.rule.length'];
    expect(lengthRule, isNot(contains('三到五句')));
    expect(lengthRule, contains('温和自然'));
    expect(lengthRule, contains('篇幅服从需要'));
    expect(calmTeacherPersona.text, isNot(contains('三句话')));
  });

  test('提示词不再保留已删除的提示阶梯与防剧透段落', () {
    final text = PromptText.instance;
    for (final removed in const [
      'request.hint_level',
      'request.review_guard',
      'request.check',
      'mode.check',
      'system.rule.review_guard',
      'system.review_spoiler_hidden',
      'system.attempt_hint',
      'system.plan_note',
    ]) {
      expect(
        text.keys,
        isNot(contains(removed)),
        reason: '已删除的段落不应回来：$removed',
      );
    }
    for (final key in text.keys) {
      expect(text[key], isNot(contains('防剧透')), reason: '$key 仍在讲防剧透');
      expect(
        text[key],
        isNot(contains('reviewMode')),
        reason: '$key 仍在讲 reviewMode',
      );
      expect(text[key], isNot(contains('跳级')), reason: '$key 仍在讲跳级');
      expect(text[key], isNot(contains('L1')), reason: '$key 仍在讲 L1 至 L5 阶梯');
    }
  });

  test('单遍替换：替换值里出现的另一个占位符不会被再展开一次', () {
    final text = PromptText.instance;
    // 用户写下的目标名里带着 {{due}}，它不能被当成归属段落的截止日期占位符。
    expect(
      text.format('system.goal', {'title': '复习 {{due}} 的定义', 'due': ''}),
      '本次标签：复习 {{due}} 的定义',
    );
  });

  test('缺少替换值时拒绝生成半截提示词', () {
    expect(
      () => PromptText.instance.format('system.time', const {}),
      throwsStateError,
    );
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/persona.dart';
import 'package:zhixin/domain/rules/text.dart';

/// 人格是纯文本配置：保存前校验字段与长度，导入导出走可粘贴的纯文本。
void main() {
  test('人格校验按标识、名称、说明、作者、正文的顺序给出第一条问题', () {
    expect(validatePersona(personaOf()), isNull);
    expect(validatePersona(personaOf(id: 'calm-teacher-2')), isNull);

    expect(validatePersona(personaOf(id: '   ')), '人格标识不能为空');
    expect(
      validatePersona(personaOf(id: 'Calm_Teacher')),
      '人格标识只能用半角小写字母、数字与连字符，并以字母或数字开头和结尾：Calm_Teacher',
    );
    expect(
      validatePersona(personaOf(id: 'calm-teacher-')),
      startsWith('人格标识只能用'),
    );
    expect(validatePersona(personaOf(name: '  ')), '人格名称不能为空');
    expect(validatePersona(personaOf(description: '')), '人格说明不能为空');
    expect(validatePersona(personaOf(author: '\n')), '人格作者不能为空');
    expect(validatePersona(personaOf(text: '')), '人格设定不能为空');
  });

  test('人格设定按码位计数，超过上限时说明超出多少字', () {
    expect(validatePersonaText(''), '人格设定不能为空');
    expect(validatePersonaText('   \n\t '), '人格设定不能为空');
    expect(validatePersonaText('一' * personaTextLimit), isNull);
    expect(
      validatePersonaText('一' * (personaTextLimit + 3)),
      '人格设定 803 字，超出上限 3 字（上限 800 字）',
    );
    expect(
      validatePersonaText('😀' * personaTextLimit),
      isNull,
      reason: '表情按码位算一个字，不会被当成两个 UTF-16 码元提前触顶',
    );
  });

  test('人格 JSON 缺字段或类型不对时返回空，多出来的成员不参与写回', () {
    expect(Persona.tryFromJson(null), isNull);
    expect(Persona.tryFromJson('calm-teacher'), isNull);
    expect(
      Persona.tryFromJson({
        'id': 'calm-teacher',
        'name': '冷静老师',
        'description': '先讲结论',
        'author': '陈思源',
      }),
      isNull,
      reason: '缺正文不能构造',
    );
    expect(
      Persona.tryFromJson({
        'id': 1,
        'name': '冷静老师',
        'description': '先讲结论',
        'author': '陈思源',
        'text': '先说结论。',
      }),
      isNull,
    );

    final persona = Persona.tryFromJson({
      'id': 'calm-teacher',
      'name': '冷静老师',
      'description': '先讲结论',
      'author': '陈思源',
      'text': '先说结论。',
      '来自新版的字段': 3,
    })!;
    expect(persona.toJson(), {
      'id': 'calm-teacher',
      'name': '冷静老师',
      'description': '先讲结论',
      'author': '陈思源',
      'text': '先说结论。',
    });
  });

  test('人格校验失败与找不到人格的异常都带给人看的说明', () {
    expect(const PersonaValidationException('人格名称不能为空').toString(), '人格名称不能为空');
    expect(
      const PersonaNotFound('calm-teacher').toString(),
      '没有这个人格：calm-teacher',
    );
  });

  test('纯文本人格按分隔线前的表头读字段，正文放在分隔线之后', () {
    const raw =
        '知新人格\n'
        '标识：calm-teacher\n'
        '名称：冷静老师\n'
        '说明：先讲结论\n'
        '作者：陈思源\n'
        'author: 备用作者\n'
        '---\n'
        '先说结论。\n'
        '再列步骤。\n';
    final draft = tryDecodePersonaPlainText(raw)!;
    expect(draft.id, 'calm-teacher');
    expect(draft.name, '冷静老师');
    expect(draft.description, '先讲结论');
    expect(draft.author, '备用作者', reason: '同名字段按读到的最后一行');
    expect(draft.text, '先说结论。\n再列步骤。');
  });

  test('没有分隔线的文本按表头逐行读，遇到第一行正文就开始当正文', () {
    final draft = tryDecodePersonaPlainText(
      '名称：冷静老师\nauthor: 陈思源\n\n先说结论再列步骤。',
    )!;
    expect(draft.id, isNull);
    expect(draft.name, '冷静老师');
    expect(draft.author, '陈思源');
    expect(draft.text, '先说结论再列步骤。');
  });

  test('纯正文中的分隔线不会截掉前文，正文里的字段名不写入表头', () {
    const body = '先说明思路。\n作者：示例\n---\n再列步骤。';
    final draft = tryDecodePersonaPlainText(body)!;
    expect(draft.author, isEmpty);
    expect(draft.text, body);
  });

  test('省略表头分隔线时，正文内的分隔线前后都计入字数限制', () {
    final body = '${'一' * (personaTextLimit - 5)}\n---\n二';
    final draft = tryDecodePersonaPlainText('名称：分步讲解\n$body')!;
    expect(draft.name, '分步讲解');
    expect(draft.text, body);
    expect(validatePersonaText(draft.text), contains('超出上限 1 字'));
  });

  test('自定义人格标识避让已有条目与保留标识', () {
    const existing = [
      Persona(
        id: 'calm-teacher',
        name: '冷静老师',
        description: '先讲结论',
        author: '陈思源',
        text: '先说结论。',
      ),
      Persona(
        id: 'calm-teacher-2',
        name: '冷静老师',
        description: '先讲结论',
        author: '陈思源',
        text: '先说结论。',
      ),
    ];

    expect(
      allocateCustomPersonaId(preferredId: 'calm-teacher', existing: existing),
      'calm-teacher-3',
    );
    expect(
      allocateCustomPersonaId(preferredId: 'new-one', existing: existing),
      'new-one',
    );
    expect(
      allocateCustomPersonaId(preferredId: ' Calm ', existing: existing),
      'custom-1',
      reason: '不合规的标识改发 custom-N',
    );
    expect(
      allocateCustomPersonaId(existing: existing, reservedIds: {'custom-1'}),
      'custom-2',
    );
  });
}

Persona personaOf({
  String id = 'calm-teacher',
  String name = '冷静老师',
  String description = '克制、先讲结论',
  String author = '陈思源',
  String text = '先说结论再列步骤。',
}) => Persona(
  id: id,
  name: name,
  description: description,
  author: author,
  text: text,
);

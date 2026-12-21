import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/models/evidence_id.dart';

void main() {
  test('带入来源按对象引用记录，只保留认得的写法且不重复', () {
    final sources = BroughtSources();
    final pageKey = EvidenceId.materialPage('material-3', 7).value;

    expect(sources.add('attempt/12'), isTrue);
    expect(sources.add('message/88'), isTrue);
    expect(sources.add(pageKey), isTrue);
    expect(sources.add('question/5'), isTrue);
    expect(sources.add('attempt/12'), isFalse);
    expect(sources.add('记录页第一条'), isFalse);
    // 升级前的坐标写法不再接受；缺少记录主键的写法也不接受。
    expect(sources.add('material_page:3:7'), isFalse);
    expect(sources.add('material_page/'), isFalse);
    expect(sources.length, 4);
    expect(sources.identities, {
      'attempt/12',
      'message/88',
      pageKey,
      'question/5',
    });

    sources.remove('message/88');
    expect(sources.identities, isNot(contains('message/88')));
    sources.clear();
    expect(sources.isEmpty, isTrue);
  });
}

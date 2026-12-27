import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/models/evidence_id.dart';

void main() {
  test('五处来源都可交给下一问，第六处不能显示已加入', () {
    final picked = BroughtSources();
    for (var n = 0; n < 5; n++) {
      expect(picked.add('message/$n'), isTrue);
    }
    expect(picked.add('message/5'), isFalse);
    expect(picked.beginSend().identities, hasLength(5));
  });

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

  test('只交给先发出的那一问，等待期间再选同一来源也保留给下一次', () {
    final sources = BroughtSources()..add('message/88');
    final first = sources.beginSend();
    expect(first.identities, {'message/88'});
    expect(() => first.identities.clear(), throwsUnsupportedError);
    expect(sources.beginSend().identities, isEmpty);
    sources
      ..add('message/88')
      ..add('attempt/25');
    first.restoreIfUnsent();
    expect(sources.beginSend().identities, {'message/88', 'attempt/25'});
    expect(sources.isEmpty, isTrue);
  });

  test('清除只可撤销一次，开始下一问、改选或换库后不再恢复旧来源', () {
    final sources = BroughtSources()..add('message/88');
    final cleared = sources.clearWithUndo();
    expect(sources.isEmpty, isTrue);
    expect(cleared.undo(), isTrue);
    expect(cleared.undo(), isFalse);
    expect(sources.identities, {'message/88'});
    final beforeSend = sources.clearWithUndo();
    expect(sources.beginSend().identities, isEmpty);
    expect(beforeSend.undo(), isFalse);
    final beforeChange = sources.clearWithUndo();
    sources.add('question/3');
    expect(beforeChange.undo(), isFalse);
    expect(sources.identities, {'question/3'});
    final beforeReplace = sources.clearWithUndo();
    sources.clear();
    expect(beforeReplace.undo(), isFalse);
    expect(sources.isEmpty, isTrue);
  });

  test('保存失败可恢复原选择，主动清空、换库或另选后不恢复旧授权', () {
    final sources = BroughtSources()..add('message/88');
    final unsent = sources.beginSend();
    unsent.restoreIfUnsent();
    expect(sources.identities, {'message/88'});
    final replaced = sources.beginSend();
    sources.clear();
    replaced.restoreIfUnsent();
    expect(sources.isEmpty, isTrue);

    sources.add('message/88');
    final old = sources.beginSend();
    sources.add('question/3');
    old.restoreIfUnsent();
    expect(sources.identities, {'question/3'});
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/refine_notice.dart';

/// 精细解析完成之后的提示语：本次扣费照常写消耗多少积分，命中本机已扣费
/// 回执时说明复用，不再出现“消耗积分”。
void main() {
  test('本次扣费时照常写明消耗的积分', () {
    expect(
      refinePageNotice(pageNo: 3, changed: true, chargedPoints: 3),
      '已精细解析第 3 页，消耗 3 积分',
    );
    expect(
      refinePageNotice(pageNo: 3, changed: false, chargedPoints: 2.5),
      '这一页没有得到新的解析结果，消耗 2.5 积分',
    );
  });

  test('命中本机已扣费回执时说明复用且本次不再扣积分', () {
    final notice = refinePageNotice(
      pageNo: 3,
      changed: true,
      chargedPoints: 0,
      reusedPoints: 3,
    );

    expect(notice, '已精细解析第 3 页，复用此前已扣费的解析结果，本次不再扣积分');
    expect(notice, isNot(contains('消耗')));
  });

  test('复用的回执本身没有扣费时不写此前扣过积分', () {
    expect(
      refinePageNotice(
        pageNo: 1,
        changed: true,
        chargedPoints: 0,
        reusedPoints: 0,
      ),
      '已精细解析第 1 页，复用此前已解析的结果，本次不扣积分',
    );
  });

  test('没有扣费也没有复用时只说明结果', () {
    expect(
      refinePageNotice(pageNo: 2, changed: true, chargedPoints: 0),
      '已精细解析第 2 页',
    );
  });

  test('范围进度只累计本次实际扣费，复用页单列说明', () {
    expect(
      refineRangeProgressText(
        from: 1,
        to: 4,
        completed: 4,
        total: 4,
        chargedPoints: 3,
      ),
      '第 1–4 页 · 已保存 4/4 页 · 本次已扣 3.0 积分',
    );
    expect(refineRangeReuseText(2), '其中 2 页复用此前已解析的结果，未再扣积分');
  });
}

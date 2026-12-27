import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/quota_text.dart';

void main() {
  test('按实际使用的服务显示已结算积分，图片与 PDF 共用一项', () {
    expect(
      modelUsageText(chatPoints: 1.2, embeddingPoints: 0.7, pdfPoints: 0.3),
      '对话 1.2 分 · 语义检索 0.7 分 · 图片与 PDF 识别 0.3 分',
    );
    expect(
      modelUsageText(chatPoints: 0, embeddingPoints: 12, pdfPoints: 0),
      '语义检索 12 分',
    );
    expect(
      modelUsageText(chatPoints: 0, embeddingPoints: 0, pdfPoints: 0),
      isEmpty,
    );
    expect(
      modelUsageText(chatPoints: 0.004, embeddingPoints: 0, pdfPoints: 0),
      '对话 0.004 分',
    );
  });

  test('每日免费额度为 0 时说明不限', () {
    expect(freeQuotaText(40), '每日免费额度 40 积分');
    expect(freeQuotaText(1000), '每日免费额度 1,000 积分');
    expect(freeQuotaText(0), '每日免费额度不限');
  });

  test('积分当日视图写明今天已扣多少、还剩多少', () {
    expect(
      pointsQuotaText(chargedPoints: 5, remainingPoints: 27),
      '今天已从积分扣除 5 分，剩余 27 分。',
    );
    expect(
      pointsQuotaText(chargedPoints: 0, remainingPoints: 1000),
      '今日未扣积分，剩余 1,000 分。',
    );
  });

  test('只给一个数字时只写那一项，不整行藏掉', () {
    expect(
      pointsQuotaText(chargedPoints: 5, remainingPoints: null),
      '今天已从积分扣除 5 分。',
    );
    expect(pointsQuotaText(chargedPoints: 0, remainingPoints: null), '今日未扣积分。');
    expect(
      pointsQuotaText(chargedPoints: null, remainingPoints: 27),
      '剩余 27 分。',
    );
  });

  test('没有开通收款时两个数字都是 null，不显示积分视图', () {
    expect(pointsQuotaText(chargedPoints: null, remainingPoints: null), '');
  });
}

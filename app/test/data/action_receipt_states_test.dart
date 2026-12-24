import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/domain/models/action_receipt.dart';

import '../support/test_db.dart';

void main() {
  test('statesForIds 批量区分有效、已撤销与已过期回执', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    final receipts = ActionReceiptRepository(rig.db, clock: clock.call);

    final activeId = await receipts.create(
      actionKind: 'test_active',
      summary: '有效回执',
      undoPayloadJson: '{"version":2,"changes":[]}',
    );
    final revertedId = await receipts.create(
      actionKind: 'test_reverted',
      summary: '已撤销回执',
      undoPayloadJson: '{"version":2,"changes":[]}',
    );
    await receipts.markReverted(revertedId);
    final expiredId = await receipts.create(
      actionKind: 'test_expired',
      summary: '过期回执',
      undoPayloadJson: '{"version":2,"changes":[]}',
      expiresAt: clock.call().add(const Duration(seconds: 10)),
    );
    clock.advance(const Duration(seconds: 10));

    final states = await receipts.statesForIds([
      activeId,
      revertedId,
      expiredId,
      'missing-id',
      activeId,
    ]);
    expect(states, {
      activeId: ReceiptState.active,
      revertedId: ReceiptState.reverted,
      expiredId: ReceiptState.expired,
      'missing-id': ReceiptState.expired,
    });
    expect(await receipts.statesForIds(const []), isEmpty);
  });
}

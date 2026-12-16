import 'package:flutter_test/flutter_test.dart';

import '../support/test_db.dart';

void main() {
  test('one transaction keeps a single stamp', () async {
    final clock = MutableTestClock();
    final rig = await openTestRig(clock: clock.call);
    addTearDown(rig.close);
    late String first;
    late String second;
    await rig.transactions.run<void>((txn) async {
      first = txn.stamp;
      clock.advance(const Duration(milliseconds: 50));
      second = txn.stamp;
    });
    expect(second, first);
  });
}

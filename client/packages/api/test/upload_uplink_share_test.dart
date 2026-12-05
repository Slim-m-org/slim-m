// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A sample taken while uploads share the link is one stream's share, so the
/// link's speed is the sum, and a small file is not queued behind big ones.
library;

import 'dart:async';

import 'package:slimm_api/src/upload_uplink.dart';
import 'package:test/test.dart';

void main() {
  test('a file sharing a link with three uploads gets a quarter of its speed',
      () async {
    final uplink = UplinkEstimate();
    final hold = Completer<void>();
    final busy = [
      for (var i = 0; i < 3; i++) uplink.sharing((a, b) => hold.future),
    ];
    uplink.record(333 * 1000, const Duration(seconds: 1));

    final share = await uplink.sharing((share, _) async => share);
    hold.complete();
    await Future.wait(busy);

    expect(share, closeTo(250 * 1000, 2000));
    expect(
      quickRequestLimit(bytesPerSecond: share),
      greaterThan(600 * 1000),
      reason: 'a 600 KB screenshot still goes as a plain request',
    );
  });
}

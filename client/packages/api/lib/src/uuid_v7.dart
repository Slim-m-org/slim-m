// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Client-minted UUIDv7s, the ids that make a create idempotent.
library;

import 'dart:math';

/// A fresh UUIDv7: time-ordered, which is what the server's storage assumes.
String newUuidV7() =>
    uuidV7At(DateTime.now().millisecondsSinceEpoch, Random.secure());

/// A UUIDv7 for the instant [now] in epoch milliseconds. Split out so a test
/// can pin the timestamp bytes, which is the part that differs on the web.
String uuidV7At(int now, Random random) {
  // Compiled to JavaScript a shift sees only the low 32 bits, so the top two bytes come from a division.
  final high = now ~/ 0x100000000;
  final bytes = <int>[
    (high >> 8) & 0xff,
    high & 0xff,
    (now >> 24) & 0xff,
    (now >> 16) & 0xff,
    (now >> 8) & 0xff,
    now & 0xff,
    ...List<int>.generate(10, (_) => random.nextInt(256)),
  ];
  bytes[6] = (bytes[6] & 0x0f) | 0x70;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}'
      '-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// When the UUIDv7 [id] was minted, in epoch milliseconds, or null when it is not one.
int? uuidV7Millis(String id) {
  final hex = id.replaceAll('-', '');
  if (hex.length != 32 || hex[12] != '7') return null;
  return int.tryParse(hex.substring(0, 12), radix: 16);
}

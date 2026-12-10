// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The emoji review's header check shares one parser with the decode bound.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/screens/admin/emoji_image_sniff.dart';

List<int> _jpeg(int w, int h, {List<int> before = const []}) => [
  0xFF, 0xD8, ...before, //
  0xFF, 0xC0, 0x00, 0x0B, 8, h >> 8, h & 255, w >> 8, w & 255, 1, 1, 0x11, 0,
];

void main() {
  test('a JPEG larger than the limit is refused, a small one passes', () {
    expect(sniffEmojiImageProblem(_jpeg(2000, 10)), tooManyPixelsProblem);
    expect(sniffEmojiImageProblem(_jpeg(64, 64)), isNull);
  });

  test('fill bytes and length-less markers before the frame still read', () {
    final big = _jpeg(
      2000,
      10,
      before: const [0xFF, 0xFF, 0xFF, 0xD0, 0xFF, 1],
    );
    expect(sniffEmojiImageProblem(big), tooManyPixelsProblem);
  });

  test('other bytes are not an image and a cut-short PNG is left alone', () {
    expect(sniffEmojiImageProblem(const [1, 2, 3, 4]), notAnImageProblem);
    expect(
      sniffEmojiImageProblem(const [
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
      ]),
      isNull,
    );
  });
}

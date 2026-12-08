// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/widgets/photo_name.dart';

void main() {
  final taken = DateTime(2026, 12, 1, 21, 14);

  test('a hash-named cache copy is named from when it was taken', () {
    expect(
      readablePhotoName(
        title: '87b4cc89a1f04e3d9b0c5d6e7f8a9b0c.jpg',
        cacheName: '87b4cc89a1f04e3d9b0c5d6e7f8a9b0c.jpg',
        taken: taken,
      ),
      'Photo 2026-12-01 21.14.jpg',
    );
  });

  test('no title falls back the same way, and a video says so', () {
    expect(
      readablePhotoName(
        title: null,
        cacheName: 'cache-copy.mov',
        taken: taken,
        isVideo: true,
      ),
      'Video 2026-12-01 21.14.mov',
    );
  });

  test('a readable title is kept as it is', () {
    expect(
      readablePhotoName(
        title: 'IMG_1234.HEIC',
        cacheName: '87b4cc89a1f04e3d9b0c5d6e7f8a9b0c.jpg',
        taken: taken,
      ),
      'IMG_1234.HEIC',
    );
  });
}

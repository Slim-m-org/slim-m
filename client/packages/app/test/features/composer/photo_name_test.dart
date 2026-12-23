// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:slimm_app/src/features/composer/widgets/photo_name.dart';
import 'package:slimm_app/src/features/messages/widgets/system_photo_picker.dart';

/// Hands out a new media id on every opening, as the Android picker does.
class _OnePhotoEachTime extends ImagePickerPlatform {
  int _next = 1000000089;

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => [XFile('/cache/${_next++}.jpg')];
}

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

  test(
    'a readable title keeps its stem and takes the cached copy extension',
    () {
      expect(
        readablePhotoName(
          title: 'IMG_1234.HEIC',
          cacheName: '87b4cc89a1f04e3d9b0c5d6e7f8a9b0c.jpg',
          taken: taken,
        ),
        'IMG_1234.jpg',
      );
    },
  );

  group('names from the Android photo picker', () {
    test('a bare media id is named from when it was picked', () {
      expect(libraryNames(['1000000089.jpg'], taken, {}), [
        'Photo 2026-12-01 21.14.jpg',
      ]);
    });

    test('a video id says video, and a real name stays', () {
      expect(libraryNames(['1000000090.MP4', 'holiday.jpg'], taken, {}), [
        'Video 2026-12-01 21.14.MP4',
        'holiday.jpg',
      ]);
    });

    test('two in the same minute are told apart', () {
      expect(libraryNames(['1000000089.jpg', '1000000091.jpg'], taken, {}), [
        'Photo 2026-12-01 21.14.jpg',
        'Photo 2026-12-01 21.14 2.jpg',
      ]);
    });

    test('a media id with few digits is not a name either', () {
      expect(libraryNames(['45678.jpg', '7'], taken, {}), [
        'Photo 2026-12-01 21.14.jpg',
        'Photo 2026-12-01 21.14',
      ]);
    });

    test('one pick after another in the same minute, too', () {
      final made = <String, int>{};
      expect(libraryNames(['1000000089.jpg', 'holiday.jpg'], taken, made), [
        'Photo 2026-12-01 21.14.jpg',
        'holiday.jpg',
      ]);
      expect(libraryNames(['1000000091.jpg', 'holiday.jpg'], taken, made), [
        'Photo 2026-12-01 21.14 2.jpg',
        'holiday.jpg',
      ]);
      expect(
        libraryNames(
          ['1000000092.jpg'],
          taken.add(const Duration(minutes: 1)),
          made,
        ),
        ['Photo 2026-12-01 21.15.jpg'],
      );
    });

    test('the picker itself remembers between two openings', () async {
      final before = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = _OnePhotoEachTime();
      addTearDown(() => ImagePickerPlatform.instance = before);
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final names = <String>{};
      for (var i = 0; i < 2; i++) {
        final pick = container.read(systemPhotoPickerProvider);
        names.add((await pick(videos: false, multiple: true)).single.name);
      }
      expect(names, hasLength(2));
    });
  });
}

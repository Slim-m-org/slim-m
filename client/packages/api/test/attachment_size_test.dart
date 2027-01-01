// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The size a video attachment may carry on the wire.
library;

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

Attachment _read(Map<String, Object?> more) => Attachment.fromJson({
      'id': 'a',
      'filename': 'clip.mp4',
      'content_type': 'video/mp4',
      'size': 10,
      ...more,
    });

void main() {
  test('width and height are read together', () {
    final video = _read({'width': 1080, 'height': 1920});
    expect((video.width, video.height), (1080, 1920));
  });

  test('left out, or only half there, there is no size', () {
    for (final more in [
      <String, Object?>{},
      {'width': 1080},
      {'height': 1920},
      {'width': 0, 'height': 1920},
      {'width': 1080, 'height': null},
    ]) {
      final video = _read(more);
      expect((video.width, video.height), (null, null), reason: '$more');
    }
  });

  test('a copy keeps it', () {
    final video = _read({'width': 1080, 'height': 1920});
    for (final copy in [video.asSpoiler, video.withTranscript(null)]) {
      expect((copy.width, copy.height), (1080, 1920));
    }
  });
}

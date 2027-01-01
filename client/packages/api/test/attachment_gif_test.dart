// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The mark on a file that is the gif of a link in its message.
library;

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

Attachment _read(Map<String, Object>? gif) => Attachment.fromJson({
      'id': 'abcd',
      'filename': 'a-cat.mp4',
      'content_type': 'video/mp4',
      'size': 3,
      'width': 498,
      'height': 280,
      if (gif != null) 'gif': gif,
    });

void main() {
  test('the link and the size are read, and a copy keeps them', () {
    const link = 'https://klipy.com/gifs/a-cat';
    final file = _read({'link': link});
    for (final one in [file, file.asSpoiler, file.withTranscript(null)]) {
      expect(one.gif?.link, link);
      expect((one.width, one.height), (498, 280));
    }
    expect(_read(null).gif, isNull);
  });
}

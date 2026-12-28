// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The mark of a message that was sent to mention nobody.
library;

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  test('a message is silent only when the server says so', () {
    Message read(Map<String, dynamic> extra) => Message.fromJson({
          'id': 'm-1',
          'channel_id': 'c-1',
          'author_id': 'u-1',
          'author_display_name': 'Claude',
          'seq': 1,
          'content': 'done',
          'created_at': 0,
          ...extra,
        });
    expect(read({'silent': true}).silent, isTrue);
    expect(read({}).silent, isFalse);
  });
}

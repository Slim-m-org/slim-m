// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every accented letter a name search folds lands on its own ASCII letter.
library;

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

const _expected = {
  'a': 'àáâãäåāăą',
  'c': 'çćč',
  'd': 'ďđ',
  'e': 'èéêëēėęě',
  'g': 'ğ',
  'i': 'ìíîïīįı',
  'l': 'ł',
  'n': 'ñńň',
  'o': 'òóôõöøōő',
  'r': 'ř',
  's': 'śşšș',
  't': 'ťț',
  'u': 'ùúûüūůűų',
  'y': 'ýÿ',
  'z': 'źżž',
};

void main() {
  for (final MapEntry(key: ascii, value: accented) in _expected.entries) {
    for (final ch in accented.split('')) {
      test('$ch folds to $ascii', () => expect(foldMarks(ch), ascii));
    }
  }

  test('ligatures expand and capitals fold', () {
    expect(foldMarks('Straße'), 'strasse');
    expect(foldMarks('Æon Œuvre'), 'aeon oeuvre');
    expect(foldMarks('JOSÉ ŘEHOŘ'), 'jose rehor');
  });

  test('one matcher for every name box', () {
    expect(nameMatches('jose', ['Jos\u{00E9}']), isTrue);
    expect(nameMatches('Jos\u{00C9}', ['jose']), isTrue);
    expect(nameMatches('  ', [null]), isTrue);
    expect(nameMatches('x', [null, 'ava']), isFalse);
  });
}

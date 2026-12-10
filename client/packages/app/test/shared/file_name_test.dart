// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `shortFileName` cuts the middle of a long stem and keeps the extension.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/file_name.dart';

String _wide(String name) => shortFileName(name, head: 10, tail: 5);
String _compact(String name) => shortFileName(name, head: 6, tail: 4);

void main() {
  test('a short name is unchanged', () {
    expect(_wide('report.pdf'), 'report.pdf');
    expect(_compact('report.pdf'), 'report.pdf');
  });

  test('a name that would not get shorter is unchanged', () {
    expect(_wide('abcdefghij12345k.txt'), 'abcdefghij12345k.txt');
  });

  test('a long name keeps its start, its end and its extension', () {
    const name =
        'b14a5232e2c2eb653f5a529687f7fd7cd4362d4c910b67f5bf2718f6ad8ab450_exif.jpg';
    expect(_wide(name), 'b14a5232e2…_exif.jpg');
    expect(_compact(name), 'b14a52…exif.jpg');
  });

  test('a long name with no extension is cut in the middle', () {
    expect(_wide('quarterly-report-final-version'), 'quarterly-…rsion');
  });

  test('a dotfile has no extension to keep', () {
    expect(_wide('.environment-production-local'), '.environme…local');
  });

  test('a multi-dot name keeps only the last extension', () {
    expect(_wide('backup-of-the-whole-site.tar.gz'), 'backup-of-…e.tar.gz');
  });

  test('a long tail after the last dot is not an extension', () {
    expect(
      _wide('release notes for v1.2 of the very big project'),
      'release no…oject',
    );
  });

  test('emoji and CJK are never split', () {
    final emoji = '\u{1F600}' * 30;
    expect(_wide('$emoji.png'), '${'\u{1F600}' * 10}…${'\u{1F600}' * 5}.png');
    expect(_compact('${'漢' * 20}.txt'), '${'漢' * 6}…${'漢' * 4}.txt');
  });
}

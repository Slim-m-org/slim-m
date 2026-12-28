// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A failure phrase is also what the debug log records, so a name put into one
/// has to be marked with `notForLog`.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _phrase = RegExp(
  r'(whatFailed:|describeApiFailure\(|describeGroupDmFailure\(|_change\(|'
  r'reportFailure(Sentence)?\(\s*[\w.]+,)',
);
final _interpolation = RegExp(
  r'\$\{((?:[^{}]|\{[^{}]*\})*)\}|\$([A-Za-z_]\w*)',
);
final _literal = RegExp(
  r"""'(?:\\.|\$\{(?:[^{}]|\{[^{}]*\})*\}|[^'\\\n])*'|"(?:\\.|\$\{(?:[^{}]|\{[^{}]*\})*\}|[^"\\\n])*"""
  '"',
);

/// Values no person chose.
const _safe = {
  '_service.label',
  'service.label',
  'service',
  'widget.noun',
  'chunk.length',
  'listed.id',
  'verb',
  'widget.moduleId',
  'formatRemaining(wait)',
};

/// The argument that starts at [from]: up to the comma or bracket that ends it.
String _argument(String source, int from) {
  var depth = 0;
  var i = from;
  while (i < source.length) {
    final literal = _literal.matchAsPrefix(source, i);
    if (literal != null) {
      i = literal.end;
      continue;
    }
    final c = source[i];
    if ('([{'.contains(c)) depth++;
    if (')]}'.contains(c) && depth-- == 0) break;
    if ((c == ',' || c == ';') && depth == 0) break;
    i++;
  }
  return source.substring(from, i);
}

List<String> unmarkedNames(String source) {
  final code = source.replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '');
  return [
    for (final phrase in _phrase.allMatches(code))
      for (final literal in _literal.allMatches(_argument(code, phrase.end)))
        for (final m in _interpolation.allMatches(literal[0]!))
          if ((m[1] ?? m[2]!) case final value
              when !_safe.contains(value) && !value.contains('notForLog('))
            value,
  ];
}

void main() {
  test('the scan finds an unmarked name', () {
    expect(unmarkedNames(r"whatFailed: 'ban $name',"), ['name']);
    expect(unmarkedNames(r"describeApiFailure('copy ${file.name}', e)"), [
      'file.name',
    ]);
    expect(unmarkedNames(r"whatFailed: 'ban ${notForLog(name)}',"), isEmpty);
  });

  test('no failure phrase carries an unmarked name', () {
    final found = [
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File && file.path.endsWith('.dart'))
          for (final value in unmarkedNames(file.readAsStringSync()))
            '${file.path}: $value',
    ];
    expect(found, isEmpty);
  });
}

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
final _appLog = RegExp(r'AppLog\.(debug|info|warning|error|at|swallowed)\(');

/// A helper that takes its phrase by position: its name, and what is before it.
final _helper = RegExp(
  r'(\w+)\(\s*((?:[\w<>?]+ \w+,\s*)*)String (?:whatFailed|what|phrase)\b',
);

/// What a record written directly may not carry: a log line holds plenty of
/// counts and ids, so only the values that read as somebody's are flagged.
final _chosen = RegExp(
  r'name\b|username|displayName|title|topic|label|nickname|query|\.path\b|'
  r'\.text\b|content',
  caseSensitive: false,
);

final _variable = RegExp(r'^\s*([A-Za-z_]\w*)\s*$');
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

/// Words the program chose itself, under a name that reads like somebody's.
const _ownWords = {
  'popout_windowing_win32.dart: SchedulerBinding.instance.schedulerPhase.name',
  "portal_screen.dart: name ?? 'no name'",
  'startup_restores.dart: name',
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

/// Every argument in the list that opens at [from].
List<String> _arguments(String source, int from) {
  final found = <String>[];
  var at = from;
  while (at < source.length) {
    final argument = _argument(source, at);
    found.add(argument);
    at += argument.length;
    if (at >= source.length || source[at] != ',') break;
    at++;
  }
  return found;
}

/// The expressions in [code] whose text ends up in the log, and whether every
/// value in one is held to be somebody's.
Iterable<(String, bool)> _phrases(String code) sync* {
  for (final phrase in _phrase.allMatches(code)) {
    yield (_argument(code, phrase.end), true);
  }
  for (final call in _appLog.allMatches(code)) {
    for (final argument in _arguments(code, call.end)) {
      yield (argument, false);
    }
  }
  for (final helper in _helper.allMatches(code)) {
    final position = ','.allMatches(helper[2]!).length;
    for (final call in RegExp('\\b${helper[1]}\\(').allMatches(code)) {
      final arguments = _arguments(code, call.end);
      if (arguments.length > position) yield (arguments[position], true);
    }
  }
}

/// [phrase], or what was assigned to it where it is only a variable's name.
Iterable<String> _values(String code, String phrase) {
  final name = _variable.firstMatch(phrase)?[1];
  if (name == null) return [phrase];
  return [
    for (final set in RegExp('\\b$name\\s*=(?![=>])').allMatches(code))
      _argument(code, set.end),
  ];
}

List<String> unmarkedNames(String source) {
  final code = source.replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '');
  return {
    for (final (phrase, strict) in _phrases(code))
      for (final value in _values(code, phrase))
        for (final literal in _literal.allMatches(value))
          for (final m in _interpolation.allMatches(literal[0]!))
            if ((m[1] ?? m[2]!) case final name
                when !_safe.contains(name) &&
                    !name.contains('notForLog(') &&
                    (strict || _chosen.hasMatch(name)))
              name,
  }.toList();
}

void main() {
  test('the scan finds an unmarked name', () {
    expect(unmarkedNames(r"whatFailed: 'ban $name',"), ['name']);
    expect(unmarkedNames(r"describeApiFailure('copy ${file.name}', e)"), [
      'file.name',
    ]);
    expect(unmarkedNames(r"whatFailed: 'ban ${notForLog(name)}',"), isEmpty);
  });

  test('the scan follows a phrase through a helper, a variable and AppLog', () {
    const helper =
        'Future<void> _run(String id, String whatFailed) async {}\n'
        r"void f() => _run(id, 'answer @${request.memberUsername}');";
    expect(unmarkedNames(helper), ['request.memberUsername']);
    const variable =
        r"final phrase = 'open ${file.name}';"
        ' g(whatFailed: phrase);';
    expect(unmarkedNames(variable), ['file.name']);
    expect(unmarkedNames(r"AppLog.info(t, 'joined ${channel.name}');"), [
      'channel.name',
    ]);
    expect(
      unmarkedNames(r"AppLog.info(t, 'sent ${parts.length} parts');"),
      isEmpty,
    );
  });

  test('no failure phrase carries an unmarked name', () {
    final found = [
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File && file.path.endsWith('.dart'))
          for (final value in unmarkedNames(file.readAsStringSync()))
            if (!_ownWords.contains('${file.uri.pathSegments.last}: $value'))
              '${file.path}: $value',
    ];
    expect(found, isEmpty);
  });
}

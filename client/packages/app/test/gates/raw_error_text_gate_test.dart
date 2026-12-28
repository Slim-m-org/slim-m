// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An exception's own text is for the log, never for a person: a failed call
/// once read "Instance of 'WebSocketException'".
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_test_support/source_gates.dart';

/// Files whose raw text no person reads as an error, each with its reason.
const _allowed = {
  'lib/src/diagnostics/debug_log.dart': 'the log itself',
  'lib/src/diagnostics/debug_log_filter.dart': 'searches the log',
  'lib/src/diagnostics/voice_harness.dart': 'prints for the test harness',
  'lib/src/features/settings/screens/admin/dock_activity_card.dart':
      "a module's own report, sent by the server",
  'lib/src/audio/interrupted_play.dart': 'tells failures apart',
  'lib/src/audio/sound_audio_context.dart': 'tells failures apart',
  'lib/src/providers/providers.dart': 'the session note of the diagnostics',
  'lib/src/desktop/self_update/self_update_failure.dart':
      'its text for the log',
};

final _caught = RegExp(r'\bcatch\s*\(\s*(\w+)');
final _apiCaught = RegExp(
  r'\bon\s+(?:api\.)?ApiException\s+catch\s*\(\s*(\w+)[^)]*\)\s*\{',
);
final _callee = RegExp(r'([\w.]+)\s*$');
final _logs = RegExp(
  r'^(?:(?:api\.)?AppLog\.\w+|(?:api\.)?reportFailure|_?log|_?diag|debugPrint)$',
);

/// The name of the call [at] is an argument of, in scrubbed [code].
String _callAround(String code, int at) {
  var depth = 0;
  for (var i = at - 1; i >= 0; i--) {
    final c = code[i];
    if (c == ')') depth++;
    if (c != '(' || depth-- > 0) continue;
    return _callee.firstMatch(code.substring(0, i))?[1] ?? '';
  }
  return '';
}

int _blockEnd(String code, int from) {
  var depth = 1;
  for (var i = from; i < code.length; i++) {
    if (code[i] == '{') depth++;
    if (code[i] == '}' && --depth == 0) return i;
  }
  return code.length;
}

/// The lines of [source] that put an exception's own text into words.
List<int> rawErrorLines(String source) {
  final code = codeOnly(source);
  final text = stripComments(source);
  final names = {
    'error',
    'cause',
    'exception',
    'lastError',
    '_lastError',
    for (final m in _caught.allMatches(code)) m[1]!,
  }.map(RegExp.escape).join('|');
  final raw = RegExp(
    r'\$(?:'
    '$names'
    r')\b|\$\{(?:\w+[?!]?\.)*(?:'
    '$names'
    r')!?(?:\.toString\(\))?\s*(?:\?\?[^}]*)?\}|\b(?:'
    '$names'
    r')!?\.toString\(\)',
  );
  return {
      for (final m in raw.allMatches(text))
        if (!_logs.hasMatch(_callAround(code, m.start))) m.start,
      for (final m in _apiCaught.allMatches(code))
        for (final said in RegExp(
          '\\b${m[1]}\\.message\\b',
        ).allMatches(code.substring(m.end, _blockEnd(code, m.end))))
          m.end + said.start,
    }.map((at) => '\n'.allMatches(source.substring(0, at)).length + 1).toList()
    ..sort();
}

void main() {
  test('no code shows an exception as it is', () {
    final found = <String>[];
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart') || _allowed.containsKey(file.path)) {
        continue;
      }
      for (final line in rawErrorLines(file.readAsStringSync())) {
        found.add('${file.path}:$line');
      }
    }
    expect(
      found,
      isEmpty,
      reason:
          'say it with reportFailureSentence, or readableFailure for a call',
    );
  });

  test('it knows the shapes that reached people', () {
    for (final shown in const [
      r"void f() { try {} catch (e) { say('Failed. $e'); } }",
      r"final s = 'Failed. ${session.lastError ?? ''}';",
      r"final s = 'Failed. ${cause ?? 'x'}';",
      'void f() { try {} on X catch (boom) { say(boom.toString()); } }',
      'void f() { try {} on api.ApiException catch (e) { say(e.message); } }',
    ]) {
      expect(rawErrorLines(shown), [1], reason: shown);
    }
    for (final fine in const [
      r"void f() { try {} catch (e) { AppLog.debug(t, 'Failed. $e'); } }",
      r"void f() { try {} catch (e) { _log('Failed', detail: '$e'); } }",
      r"// 'Failed. $error'",
    ]) {
      expect(rawErrorLines(fine), isEmpty, reason: fine);
    }
  });
}

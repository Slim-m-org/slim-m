// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A long-lived provider that holds state outlives a sign-out, so it has to say
/// what becomes of that state when the next person signs in.
///
/// A new one passes by calling `followSession` or `onSessionChange`
/// (`providers/session_scope.dart`), or by being cleared in
/// `sync_session_end.dart` where order matters. One that belongs to the device
/// rather than the person is added to `session_follow_allow.txt`.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_test_support/source_gates.dart';

const _allowlist = 'test/session_follow_allow.txt';
const _sessionEnd = 'lib/src/sync/providers/sync_session_end.dart';

final _declared = RegExp(
  r'^final\s+(\w+)\s*=\s*(?:Notifier|AsyncNotifier|StateNotifier|ChangeNotifier|State)Provider\b(?!\.autoDispose)',
  multiLine: true,
);
final _follows = RegExp(
  r'\b(?:followSession|onSessionChange|onPersonChange|refetchForSession)\s*\(',
);

/// From [open], a bracket in comment-free [code], to just past the one closing it.
int _closing(String code, int open) {
  var depth = 0;
  for (var i = open; i < code.length; i++) {
    if ('([{'.contains(code[i])) depth++;
    if (')]}'.contains(code[i]) && --depth == 0) return i + 1;
  }
  return code.length;
}

/// The declaration from [start] to its closing semicolon.
String _statement(String code, int start) {
  var i = start;
  while (i < code.length && code[i] != ';') {
    i = '([{'.contains(code[i]) ? _closing(code, i) : i + 1;
  }
  return code.substring(start, i);
}

/// The body of the class [name], wherever it is declared, or nothing.
String _classBody(Iterable<String> sources, String name) {
  for (final code in sources) {
    final at = RegExp('\\bclass $name\\b').firstMatch(code);
    if (at == null) continue;
    final open = code.indexOf('{', at.end);
    return code.substring(open, _closing(code, open));
  }
  return '';
}

/// Every long-lived state provider that neither follows the session nor is cleared with it.
Set<String> _outliving() {
  final sources = [
    for (final file in Directory('lib/src').listSync(recursive: true))
      if (file is File && file.path.endsWith('.dart'))
        codeOnly(file.readAsStringSync()),
  ];
  final cleared = codeOnly(File(_sessionEnd).readAsStringSync());
  final found = <String>{};
  for (final code in sources) {
    for (final match in _declared.allMatches(code)) {
      final name = match.group(1)!;
      final statement = _statement(code, match.start);
      // The notifier a `.new` or an arrow names does the following in its build.
      final notifier = RegExp(
        r'(\w+)\.new\b|=>\s*(\w+)\(',
      ).firstMatch(statement);
      final body = notifier == null
          ? ''
          : _classBody(sources, notifier.group(1) ?? notifier.group(2)!);
      if (_follows.hasMatch(statement) || _follows.hasMatch(body)) continue;
      if (RegExp('\\b$name\\b').hasMatch(cleared)) continue;
      found.add(name);
    }
  }
  return found;
}

void main() {
  test('a new long-lived provider says what a sign-out does to it', () {
    final found = _outliving();
    final allowed = {
      for (final line in File(_allowlist).readAsLinesSync())
        if (line.trim().isNotEmpty && !line.startsWith('#')) line.trim(),
    };
    expect(
      found.difference(allowed),
      isEmpty,
      reason:
          'call followSession(ref) in it, or list it in $_allowlist if it '
          'belongs to the device and not the person',
    );
    expect(
      allowed.difference(found),
      isEmpty,
      reason: 'gone, or follows the session now: delete from $_allowlist',
    );
  });

  test('the scan still sees both kinds', () {
    final found = _outliving();
    expect(found, contains('themeSelectionProvider'));
    expect(found, isNot(contains('openModulePanelProvider')));
    expect(found, isNot(contains('modulePanelRunsProvider')));
    expect(found, isNot(contains('messageExtrasProvider')));
  });
}

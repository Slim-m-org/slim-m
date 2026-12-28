// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A scroll animated for [Duration.zero] never moves and throws, so a length
/// that reduced motion can zero goes through `glideTo` or `glideToPage`.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_test_support/source_gates.dart';

/// Animations that are not scrolls, which take a zero length happily.
const _notScrolls = {'lib/src/features/messages/widgets/swipe_to_reply.dart'};

final _call = RegExp(r'\.animateTo(Page)?\(');
final _duration = RegExp(r'duration:\s*([^,)]+)');

void main() {
  test('no scroll is animated for a length that can be zero', () {
    final offenders = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      if (_notScrolls.contains(file.path)) continue;
      final code = stripComments(file.readAsStringSync());
      for (final call in _call.allMatches(code)) {
        final end = code.indexOf(';', call.end);
        final length = _duration.firstMatch(code.substring(call.end, end));
        if (length == null) continue;
        final said = length.group(1)!.trim();
        if (!RegExp(r'^AppMotion\.\w+$').hasMatch(said)) {
          offenders.add('${file.path}: $said');
        }
      }
    }
    expect(offenders, isEmpty);
  });
}

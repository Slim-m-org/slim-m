// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every place that starts a call is listed here with what it stands for, so a new way to join
/// cannot arrive without somebody saying whether a person pressed for it. One that nobody
/// pressed for goes through `joinAs`, `joinMoved` or `joinAgain` and into the table of
/// `test/features/voice/voice_hang_up_test.dart`.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_test_support/source_gates.dart';

/// A call to one of the controller's ways of joining; a string's `join` takes another argument.
final _join = RegExp(
  r'(?:\b(?:controller|voice)|voiceControllerProvider\.notifier\))'
  r'\s*\.\s*(join|joinMuted|joinMoved|joinAs|joinWaited|joinAgain)\(|'
  r'\b(?:serverWord|_rejoin)\s*\.\s*(joinAgain)\(|\b(_join)\(\s*channelId,',
);

const _allowed = <String, Map<String, int>>{
  // The diagnostics harness, started by hand.
  'diagnostics/voice_harness.dart': {'join': 1},
  // Join call and Rejoin on a board: presses, and the one that waited for the server.
  'features/canvas/widgets/canvas_join_call.dart': {'join': 2, 'joinWaited': 1},
  // A restored call: unasked after a restart, a press once its person says yes.
  'features/voice/providers/call_restore.dart': {'joinAs': 1},
  // Answering a ring.
  'features/voice/providers/dm_call_ring_controller.dart': {'join': 1},
  'features/voice/providers/dm_call_ring_system_call.dart': {'join': 1},
  // A moderator's move.
  'features/voice/providers/voice_move_follower.dart': {'joinMoved': 1},
  // Unasked: after a drop, or because a call went deaf.
  'features/voice/providers/voice_rejoin.dart': {'_join': 1},
  'features/voice/providers/voice_sfu_connect.dart': {'joinAgain': 1},
  // Presses and arrivals on the call page; a delayed one goes through joinWaited.
  'features/voice/screens/voice_screen.dart': {
    'join': 6,
    'joinMuted': 1,
    'joinWaited': 1,
  },
  // "Join again" on the notice of a call nobody can be heard in.
  'features/voice/widgets/call_privacy_notices.dart': {'join': 1},
  // A tap on a voice channel's row.
  'features/voice/widgets/voice_channel_tap.dart': {'join': 1},
};

void main() {
  test('every way to join a call is accounted for', () {
    final found = <String, Map<String, int>>{};
    final files = Directory('lib/src')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));
    for (final file in files) {
      final path = file.path.replaceAll(r'\', '/').substring('lib/src/'.length);
      for (final m in _join.allMatches(codeOnly(file.readAsStringSync()))) {
        final name = m[1] ?? m[2] ?? m[3]!;
        final calls = found.putIfAbsent(path, () => {});
        calls[name] = (calls[name] ?? 0) + 1;
      }
    }

    expect(found, _allowed);
  });
}

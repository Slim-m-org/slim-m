// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Microphone captures a swap replaced, freed only once nothing records; see docs/voice-input-gate.md.
library;

import 'voice_teardown_step.dart';

/// The Linux and Windows engine can lock up for good when a microphone source is freed while the recording runs.
///
/// Each session has its own list: another account's session closing must not free what the running call replaced.
class ReplacedCaptures {
  final _held = <Future<void> Function()>[];

  int get length => _held.length;

  /// Keeps a capture nothing sends any more; [close] frees it.
  void hold(Future<void> Function() close) => _held.add(close);

  /// Frees every held capture, past one that will not close; only for a moment when the recording has ended.
  Future<void> free() async {
    final held = _held.toList();
    _held.clear();
    for (final close in held) {
      await teardownStep(close);
    }
  }
}

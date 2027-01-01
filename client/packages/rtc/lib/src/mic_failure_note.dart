// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one reason a call shows for a microphone that does not work.
library;

import 'dart:async';

import 'mic_failure.dart';

/// Keeps the last [MicFailureReason] until the microphone works again.
class MicFailureNote {
  MicFailureNote(this._osBlocked);

  final OsMicBlockProbe _osBlocked;
  final _changes = StreamController<MicFailureReason?>.broadcast();
  MicFailureReason? _current;

  /// Null while the microphone works.
  MicFailureReason? get current => _current;
  Stream<MicFailureReason?> get changes => _changes.stream;

  /// Records [reason] at once, then upgrades it when the OS says it is blocking us.
  Future<void> note(MicFailureReason reason) async {
    _set(reason);
    final refined = await refineMicFailure(reason, _osBlocked);
    if (refined != reason && _current == reason) _set(refined);
  }

  void clear() => _set(null);

  void _set(MicFailureReason? next) {
    if (next == _current) return;
    _current = next;
    if (!_changes.isClosed) _changes.add(next);
  }

  Future<void> dispose() => _changes.close();
}

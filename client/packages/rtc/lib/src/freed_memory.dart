// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Hands memory a call has freed back to the system (see docs/stopped-tracks.md).
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'freed_memory_trim_none.dart'
    if (dart.library.io) 'freed_memory_trim_io.dart';

/// Long enough for encoders and connections to be gone after a stop.
const kFreedMemoryWait = Duration(seconds: 5);

/// Asks the allocator once for its unused pages after the last of several stops.
///
/// Only on Linux, whose glibc keeps what many threads freed.
class FreedMemory {
  FreedMemory({
    bool? linux,
    this.wait = kFreedMemoryWait,
    Future<bool> Function() trim = trimFreedMemory,
  })  : _trim = trim,
        _linux = linux ?? lk.lkPlatformIs(lk.PlatformType.linux);

  /// For a call with nothing native behind it.
  FreedMemory.untouched() : this(linux: false);

  final Duration wait;
  final bool _linux;

  /// False when this system has no such call.
  final Future<bool> Function() _trim;
  static bool _saidMissing = false;
  bool _missing = false;
  Timer? _next;

  /// Something large was let go of; more of it within [wait] starts the wait again.
  void giveBackSoon() {
    if (!_linux || _missing) return;
    _next?.cancel();
    _next = Timer(wait, () => unawaited(_giveBack()));
  }

  Future<void> _giveBack() async {
    try {
      _missing = !await _trim();
    } on Object catch (error, stack) {
      AppLog.swallowed(
          LogTag.voice, 'Could not give freed memory back', error, stack);
      return;
    }
    if (!_missing || _saidMissing) return;
    _saidMissing = true;
    AppLog.info(
        LogTag.voice, 'This system has no malloc_trim; freed memory stays');
  }
}

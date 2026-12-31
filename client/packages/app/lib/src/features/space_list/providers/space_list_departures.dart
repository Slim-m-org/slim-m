// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Signs this device out of what another one removed everywhere, once nothing is lost by it (decision 0174).
library;

import 'dart:async';

import 'space_list_host.dart';
import 'space_list_records.dart';
import 'space_list_state.dart';

class SpaceListDepartures {
  SpaceListDepartures(
    this._host, {
    required this.saved,
    required this.signedOut,
    required this.changed,
  });

  final SpaceListHost _host;
  final SavedSpaceList Function() saved;

  /// Notes that this device was signed out of a Space, so nobody finds that without a word.
  final Future<void> Function(DeviceSpace space) signedOut;
  final void Function() changed;

  /// How soon a sign-out that had to wait is tried again; asks nothing but this device.
  static const retry = Duration(minutes: 1);

  /// Going right now, so a row does not come back for a moment as a signed-out one.
  final Set<String> going = {};
  Timer? _timer;
  bool _disposed = false;

  bool get waits => _timer != null;

  Future<void> leave() async {
    _timer?.cancel();
    _timer = null;
    if (!saved().on || _disposed) return;
    var waits = false;
    for (final space in _host.spaces()) {
      if (_host.isOfficial(space.origin) || space.trial) continue;
      final state = saved().records.of(space.origin)?.state;
      if (state != SpaceRecordState.gone) continue;
      if (space.username == null) {
        // It may be a trial account, which nobody could sign back in to.
        waits = waits || space.signedIn;
        continue;
      }
      if (!going.add(space.origin)) continue;
      try {
        if (!await _host.leave(space.origin)) {
          waits = true;
        } else if (space.signedIn) {
          await signedOut(space);
        }
      } finally {
        going.remove(space.origin);
        changed();
      }
    }
    if (!waits || _disposed) return;
    _timer?.cancel();
    _timer = Timer(retry, () => unawaited(leave()));
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}

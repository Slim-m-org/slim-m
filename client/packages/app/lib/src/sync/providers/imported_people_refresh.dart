// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What `imported_people.changed` sets off: copied people were hidden or
/// claimed, so names, rosters and open channels are read again.
///
/// The frame has no fields and may arrive many times over, so a burst of them
/// is one read.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../features/channels/providers/open_channel_rehydrate.dart';
import '../../features/members/providers/user_profiles.dart';
import '../../features/messages/providers/message_extras.dart';
import '../../providers/providers.dart';
import 'sync_ephemeral_reset.dart';
import 'sync_live_refresh.dart';

/// How long after the first frame of a burst everything is read.
@visibleForTesting
var importedPeopleSettle = const Duration(seconds: 1);

class ImportedPeopleRefresh {
  ImportedPeopleRefresh(this._ref);

  final Ref _ref;
  Timer? _wait;

  /// [channels] reads the channel list again, for what names its conversations.
  void heard(Future<void> Function() channels) {
    if (_wait?.isActive ?? false) return;
    _wait = Timer(importedPeopleSettle, () {
      _ref.read(batchProfilesControllerProvider.notifier).rereadHeld();
      refreshRosterAfterReconnect(_ref);
      // Claimed messages changed author, so no page read before now holds.
      _ref.read(messageExtrasProvider.notifier).forgetAllPages();
      rehydrateOpenChannels(_ref.read);
      rereadOpenPins(_ref);
      unawaited(
        channels().catchError(
          api.ignoreError(api.LogTag.sync, 'read the channels again'),
        ),
      );
    });
  }

  void dispose() => _wait?.cancel();
}

final importedPeopleRefreshProvider = Provider<ImportedPeopleRefresh>((ref) {
  // The next person signed in here is owed nothing from a wait already running.
  ref.watch(sessionProvider.select((s) => s.tokens?.userId));
  final refresh = ImportedPeopleRefresh(ref);
  ref.onDispose(refresh.dispose);
  return refresh;
});

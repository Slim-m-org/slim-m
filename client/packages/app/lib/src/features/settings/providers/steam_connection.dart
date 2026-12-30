// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The "share what I'm playing" switch in Activity (decision 0115). The server holds the switch, because it
/// is what lets it ask Steam about this member, so a change is a request and
/// the switch shows the choice at once while the request is in flight.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import 'linked_accounts.dart';
import 'settings_actions.dart';
import '../../../providers/session_scope.dart';

class SteamConnectionState {
  const SteamConnectionState({this.sharing, this.sharingError});

  final String? sharingError;

  /// The switch as just chosen, until the refetched link says the same.
  final bool? sharing;
}

class SteamConnection extends Notifier<SteamConnectionState> {
  @override
  SteamConnectionState build() {
    followSession(ref);
    return const SteamConnectionState();
  }

  void dismissSharingError() =>
      state = SteamConnectionState(sharing: state.sharing);

  Future<void> setSharing(bool enabled) async {
    state = SteamConnectionState(sharing: enabled);
    final error = await _guarded(
      whatFailed: 'change what Steam shares',
      action: () async {
        await ref
            .read(settingsActionsProvider)
            .setSteamSharing(enabled: enabled);
        ref.invalidate(myLinkedAccountsProvider);
        await ref.read(myLinkedAccountsProvider.future);
      },
    );
    state = SteamConnectionState(sharingError: error);
  }
}

final steamConnectionProvider =
    NotifierProvider<SteamConnection, SteamConnectionState>(
      SteamConnection.new,
    );

/// Runs [action], answering null on success or the sentence to show.
Future<String?> _guarded({
  required String whatFailed,
  required Future<void> Function() action,
}) async {
  try {
    await action();
    return null;
  } on api.ApiException catch (error, stack) {
    return reportFailureSentence(api.LogTag.ui, whatFailed, error, stack);
  }
}

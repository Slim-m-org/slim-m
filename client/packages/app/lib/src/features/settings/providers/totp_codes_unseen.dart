// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the server may hold recovery codes this person never saw: it issued
/// them and the answer was lost, or the app closed before showing them.
///
/// Set before a request that issues codes and kept until a set is on screen,
/// so Settings can point at new ones while there is still a phone to do it with.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';

String totpCodesUnseenKey(String userId) => 'slimm.totp.codes_unseen.$userId';

/// Whether a failed request for codes may still have issued them.
bool mayHaveIssuedCodes(api.ApiException error) => switch (error) {
  api.ConflictException() || api.ServerException() => true,
  api.TransportException(:final fate) => fate == api.RequestFate.maybeApplied,
  _ => false,
};

class TotpCodesUnseen extends Notifier<bool> {
  String? _key;

  /// Set once [mark] has spoken, so a read still in flight does not undo it.
  bool _marked = false;

  @override
  bool build() {
    followSession(ref);
    _marked = false;
    final userId = ref.read(sessionProvider).tokens?.userId;
    _key = userId == null ? null : totpCodesUnseenKey(userId);
    _load(_key);
    return false;
  }

  Future<void> _load(String? key) async {
    if (key == null) return;
    try {
      final prefs = await ref.read(preferencesProvider.future);
      if (key == _key && !_marked) state = prefs.getBool(key) ?? false;
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.auth,
        'Could not read whether the recovery codes were shown',
        error,
        stack,
      );
    }
  }

  Future<void> mark(bool unseen) async {
    final key = _key;
    if (key == null) return;
    _marked = true;
    state = unseen;
    try {
      final prefs = await ref.read(preferencesProvider.future);
      unseen ? await prefs.setBool(key, true) : await prefs.remove(key);
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.auth,
        'Could not note whether the recovery codes were shown',
        error,
        stack,
      );
    }
  }
}

final totpCodesUnseenProvider = NotifierProvider<TotpCodesUnseen, bool>(
  TotpCodesUnseen.new,
);

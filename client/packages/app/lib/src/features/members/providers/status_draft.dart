// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Status text typed but not yet saved, so it outlives the field it was typed
/// in: a window turning phone-narrow rebuilds the channel list and takes the
/// rail's status menu with it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/session_scope.dart';

/// [over] is the saved status the person was editing; once that has moved on,
/// the draft is stale and no field takes it up.
typedef StatusDraft = ({String over, String text});

final statusDraftProvider = StateProvider<StatusDraft?>((ref) {
  followSession(ref);
  return null;
});

/// What a status field opens with when the saved status is [current].
String statusFieldSeed(StatusDraft? draft, String current) =>
    draft != null && draft.over == current ? draft.text : current;

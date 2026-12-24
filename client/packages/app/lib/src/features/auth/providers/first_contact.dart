// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which addresses were met for the first time in this run, so a sign-in can be offered to somebody new.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'server_identity_proof.dart';

/// Identity handles of the addresses first met during this run, so the
/// sign-in that follows does not treat a key saved a moment ago as known.
final firstContactServersProvider = StateProvider<Set<String>>(
  (ref) => const {},
);

/// Ends [server]'s first contact once a sign-in to it succeeds, so the next
/// visit in this run is a return to a Space whose key is now known.
void endFirstContact(StateController<Set<String>> firstContact, Uri server) {
  final handle = identityHandleFor(server);
  firstContact.update((handles) => {...handles}..remove(handle));
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which Spaces were met and never signed in to, so a sign-in can be offered to somebody new.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_platform/platform.dart' show KeyStore;

import 'server_identity_proof.dart';

/// Identity handles of those addresses, so a sign-in does not treat a key
/// saved a moment ago as known.
final firstContactServersProvider = StateProvider<Set<String>>(
  (ref) => const {},
);

/// Says "met, never signed in", so it outlasts a reload and a pinned key does not undo it.
String firstContactMarkFor(Uri server) => 'first_contact:${server.origin}';

/// Says a sign-in to it once succeeded here, which wins over a missing key:
/// some Spaces never get one pinned.
String signedInMarkFor(Uri server) => 'signed_in:${server.origin}';

/// A key store that fails must not stop a sign-in, so it is only logged.
Future<T?> _tolerated<T>(Future<T> Function() ask) async {
  try {
    return await ask();
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.auth,
      'Could not reach the key store',
      error,
      stack,
    );
    return null;
  }
}

Future<bool> _signedInBefore(KeyStore keyStore, Uri server) async =>
    await _tolerated(() => keyStore.read(signedInMarkFor(server))) != null;

/// Whether nobody on this install has signed in to [server]: it carries no
/// "signed in" mark, and either no key was ever pinned for it or it still
/// carries the first-contact mark.
Future<bool> neverSignedIn(KeyStore keyStore, Uri server) async =>
    !await _signedInBefore(keyStore, server) &&
    (await _tolerated(() => keyStore.read(identityHandleFor(server))) == null ||
        await _tolerated(() => keyStore.read(firstContactMarkFor(server))) !=
            null);

/// Records that [server] is met and not yet signed in to.
Future<void> noteFirstContact(
  StateController<Set<String>> firstContact,
  KeyStore keyStore,
  Uri server,
) async {
  if (await _signedInBefore(keyStore, server)) return;
  final handle = identityHandleFor(server);
  firstContact.update((handles) => {...handles, handle});
  await _tolerated(() => keyStore.put(firstContactMarkFor(server), '1'));
}

/// Takes up the mark an earlier run left, if it left one.
Future<void> recallFirstContact(
  StateController<Set<String>> firstContact,
  KeyStore keyStore,
  Uri server,
) async {
  final mark = await _tolerated(
    () => keyStore.read(firstContactMarkFor(server)),
  );
  if (mark == null) return;
  firstContact.update((handles) => {...handles, identityHandleFor(server)});
}

/// Ends [server]'s first contact once a sign-in to it succeeds.
Future<void> endFirstContact(
  StateController<Set<String>> firstContact,
  KeyStore keyStore,
  Uri server,
) async {
  final handle = identityHandleFor(server);
  firstContact.update((handles) => {...handles}..remove(handle));
  await _tolerated(() => keyStore.put(signedInMarkFor(server), '1'));
  await _tolerated(() => keyStore.delete(firstContactMarkFor(server)));
}

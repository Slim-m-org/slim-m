// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reading a server's identity and asking it to prove it holds the key
/// (decision 0036): a copied public key alone no longer passes for the server.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_platform/platform.dart' show KeyStore;

/// The handle a server's pinned public key is stored under, one per address:
/// a session token is per-account, but this is a property of the address
/// itself and must survive across every account ever signed into it.
String identityHandleFor(Uri address) => 'server_identity:${address.origin}';

/// How a server answered `/version` and the identity challenge.
enum IdentityAnswer {
  /// Nothing came back from one of the two requests.
  unanswered,

  /// It answered, but not with a slim-m `/version`.
  notSlim,

  /// A 5xx answered in its place. No verdict either.
  foreign,

  /// The challenge got a web page or other unreadable reply; [weighAnswer] says what it means.
  garbled,

  /// It said it is busy (429 or 503), which says nothing about its key.
  busy,

  /// A slim-m server that gave no valid proof, as one older than the challenge does.
  unproven,

  /// It signed the challenge with the key it reports.
  proven,

  /// It answered the challenge with a signature its key does not verify.
  disproven,
}

/// What a server said about its identity, and how far it proved it.
typedef IdentityReading = ({
  IdentityAnswer answer,
  api.ServerIdentity? identity,
});

/// Whether [error] came from a server that answered, not from one nothing came back from.
bool serverAnswered(Object error) =>
    error is! api.TransportException || error is api.UnreadableReplyException;

/// Whether [error] is a server saying it is busy, which says nothing about its key.
///
/// An ambient recheck of a signed-in session reads it as no verdict; a caller about to send a secret asks again first.
bool serverBusy(Object error) =>
    error is api.RateLimitedException || error is api.UnavailableException;

/// Whether [error] is a failing status no working slim-m server gives, such as a proxy's 502.
bool notFromServer(Object error) =>
    error is api.ServerException && error.statusCode >= 500;

/// Asks [client] to sign a fresh challenge and checks it against [identity]'s key.
Future<IdentityAnswer> challengeIdentity(
  api.SlimmApi client,
  api.ServerIdentity identity,
) async {
  final random = Random.secure();
  final challenge = Uint8List.fromList(
    List.generate(32, (_) => random.nextInt(256)),
  );
  final api.IdentityProof proof;
  try {
    proof = await client.proveIdentity(challenge);
  } catch (error, stack) {
    api.reportFailure(
      api.LogTag.auth,
      'prove the server identity',
      error,
      stack,
    );
    if (serverBusy(error)) return IdentityAnswer.busy;
    if (error is api.UnreadableReplyException) return IdentityAnswer.garbled;
    if (notFromServer(error)) return IdentityAnswer.foreign;
    return serverAnswered(error)
        ? IdentityAnswer.unproven
        : IdentityAnswer.unanswered;
  }
  if (proof.publicKey != identity.publicKey) return IdentityAnswer.disproven;
  return await verifyIdentityProof(
        identity.publicKey,
        challenge,
        proof.signature,
      )
      ? IdentityAnswer.proven
      : IdentityAnswer.disproven;
}

/// Whether [signature] is [publicKey]'s Ed25519 signature over the proof context and [challenge].
Future<bool> verifyIdentityProof(
  String publicKey,
  List<int> challenge,
  String signature,
) async {
  final List<int> key;
  final List<int> signed;
  try {
    key = base64.decode(publicKey);
    signed = base64.decode(signature);
  } on FormatException {
    return false;
  }
  if (key.length != 32 || signed.length != 64) return false;
  return Ed25519().verify(
    [...api.identityProofContext, ...challenge],
    signature: Signature(
      signed,
      publicKey: SimplePublicKey(key, type: KeyPairType.ed25519),
    ),
  );
}

/// A web page in reply to the challenge only waits where [key] has proven
/// itself at [server] before; elsewhere it reads as a server without the route.
Future<IdentityAnswer> weighAnswer(
  KeyStore keyStore,
  Uri server,
  String key,
  IdentityAnswer answer,
) async {
  if (answer != IdentityAnswer.garbled) return answer;
  try {
    final proved = await keyStore.read(identityProofHandleFor(server));
    return proved == key ? IdentityAnswer.foreign : IdentityAnswer.unproven;
  } catch (error, stack) {
    api.reportFailure(api.LogTag.auth, 'read a proved key', error, stack);
    return IdentityAnswer.foreign;
  }
}

/// The handle the last key an address proved is stored under, beside its pin.
String identityProofHandleFor(Uri address) =>
    'server_identity_proved:${address.origin}';

/// Whether [reading] holds up [pinned] for [server]: proven, or unproven by a
/// server that has never proven that key, as an older one never has.
///
/// A proof is remembered, so the same address later skipping it counts against it.
Future<bool> holdsPinnedKey(
  KeyStore keyStore,
  Uri server,
  String pinned,
  IdentityReading reading,
) async {
  if (reading.identity?.publicKey != pinned) return false;
  final handle = identityProofHandleFor(server);
  switch (reading.answer) {
    case IdentityAnswer.proven:
      try {
        await keyStore.put(handle, pinned);
      } catch (error, stack) {
        // The proof was good; only the memory of it is lost.
        api.reportFailure(api.LogTag.auth, 'save a proved key', error, stack);
      }
      return true;
    case IdentityAnswer.unproven:
      return await keyStore.read(handle) != pinned;
    case IdentityAnswer.unanswered ||
        IdentityAnswer.foreign ||
        IdentityAnswer.garbled ||
        IdentityAnswer.busy ||
        IdentityAnswer.notSlim ||
        IdentityAnswer.disproven:
      return false;
  }
}

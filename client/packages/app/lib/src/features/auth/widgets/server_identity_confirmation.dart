// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The orchestration behind confirming a server's identity: probing
/// `/version`, comparing against whatever this app already pinned for that
/// address, and deciding whether a human needs to see the changed-key warning
/// before a connection may proceed.
///
/// Shared by every entry point that commits to a server address - sign-in,
/// the invite dialog, the manual dialog, and the official-server button -
/// so the same pin is read and written no matter which door someone used.
///
/// A relaunch of a signed-in session never reaches this: `restoreSession` is
/// network-free, so `ServerIdentityChangeGate` re-probes it instead.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_platform/platform.dart' show KeyStore;

import '../../../providers/providers.dart';
import '../../../routing/page_transitions.dart';
import '../providers/foreign_answers.dart';
import '../providers/server_identity_proof.dart';
import 'server_busy_step.dart';

export '../providers/server_identity_proof.dart' show identityHandleFor;
import 'server_identity_changed_step.dart';

/// Whether a slim-m server at an address has had its identity pinned in
/// [keyStore]; a store that cannot be read knows of none.
Future<bool> Function(Uri server) pinnedIdentityCheck(KeyStore keyStore) =>
    (server) async {
      try {
        return await keyStore.read(identityHandleFor(server)) != null;
      } catch (error, stack) {
        api.reportFailure(api.LogTag.auth, 'read a pinned key', error, stack);
        return false;
      }
    };

Future<String?> _pinnedKey(KeyStore keyStore, Uri server) async {
  try {
    return await keyStore.read(identityHandleFor(server));
  } catch (error, stack) {
    api.reportFailure(api.LogTag.auth, 'read a pinned key', error, stack);
    return null;
  }
}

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

const _away = 'the server is not answering';

/// What `/version` and the identity challenge said, read before deciding anything.
typedef ServerIdentityProbe = IdentityReading;

/// Reads [server]'s identity without pinning or navigating, so a dialog can
/// show it is waiting and close before [settleServerIdentity] runs.
///
/// [requireSlimServer] is for a caller about to send a password: an address
/// that answers without a slim-m `/version` throws
/// [api.NotASlimServerException], and a pinned one that does not answer as
/// itself throws instead of counting as unknown.
Future<ServerIdentityProbe> probeServerIdentity(
  WidgetRef ref,
  Uri server, {
  bool requireSlimServer = false,
}) async {
  final keyStore = ref.read(keyStoreProvider);
  final answers = ref.read(foreignAnswersProvider);
  final client = ref.read(probeApiProvider)(server);
  try {
    final api.Version version;
    try {
      version = await client.version();
    } catch (error, stack) {
      final unread = await _unreadVersion(
        keyStore,
        answers,
        server,
        error,
        stack,
        requireSlimServer: requireSlimServer,
      );
      if (unread == null) rethrow;
      return unread;
    }
    final identity = version.identity;
    if (identity == null) {
      return (answer: IdentityAnswer.unproven, identity: null);
    }
    return await _proven(
      keyStore,
      answers,
      client,
      server,
      identity,
      requireSlimServer: requireSlimServer,
    );
  } finally {
    client.close();
  }
}

/// What a failed `/version` leaves known; null when the caller should see the failure itself.
Future<ServerIdentityProbe?> _unreadVersion(
  KeyStore keyStore,
  ForeignAnswers answers,
  Uri server,
  Object error,
  StackTrace stack, {
  required bool requireSlimServer,
}) async {
  final notSlim = error is api.NotASlimServerException;
  if (!notSlim) {
    api.reportFailure(
      api.LogTag.auth,
      'confirm the server identity',
      error,
      stack,
    );
  }
  if (serverBusy(error)) {
    return (answer: IdentityAnswer.busy, identity: null);
  }
  final answered = serverAnswered(error);
  final pinned = await pinnedIdentityCheck(keyStore)(server);
  if (requireSlimServer) {
    if (pinned && answered) {
      if (!answers.accepted(server)) {
        answers.seen(server);
        throw const api.ServerNotAnsweringException(_away);
      }
    } else if (pinned || notSlim) {
      return null;
    }
  }
  return (
    answer: answered && !pinned
        ? IdentityAnswer.notSlim
        : IdentityAnswer.unanswered,
    identity: null,
  );
}

/// What the identity challenge says about the key `/version` presented.
Future<ServerIdentityProbe> _proven(
  KeyStore keyStore,
  ForeignAnswers answers,
  api.SlimmApi client,
  Uri server,
  api.ServerIdentity identity, {
  required bool requireSlimServer,
}) async {
  final held = await _pinnedKey(keyStore, server);
  var answer = await weighAnswer(
    keyStore,
    server,
    identity.publicKey,
    await challengeIdentity(client, identity),
  );
  // Only the pinned key can wait for its proof: another key is judged now, and a first one is pinned.
  if (answer == IdentityAnswer.foreign && held != identity.publicKey) {
    answer = IdentityAnswer.unproven;
  }
  final silent =
      answer == IdentityAnswer.unanswered || answer == IdentityAnswer.foreign;
  final waved = answer == IdentityAnswer.foreign && answers.accepted(server);
  if (requireSlimServer && silent && !waved && held != null) {
    if (answer == IdentityAnswer.foreign) answers.seen(server);
    throw const api.ServerNotAnsweringException(_away);
  }
  if (!silent) answers.gone(server);
  return (
    answer: answer == IdentityAnswer.foreign
        ? IdentityAnswer.unanswered
        : answer,
    identity: identity,
  );
}

/// Probes the chosen address's identity and pins it, trust-on-first-use
/// style: the first key seen is pinned silently, a match is silent, and a
/// changed key is a hard stop with a full-screen warning.
///
/// Returns whether it is safe to continue with [server]. An unreachable one is
/// treated as unknown rather than blocked: sign-in surfaces a real connection
/// failure with more authority than a probe run during onboarding ever could.
/// A slim-m server that reports no identity, or cannot prove it holds its key,
/// is unknown only while nothing is pinned for it; once a key is pinned, each
/// of those is a change, and goes through the same warning as a different key.
/// A proxy's error or web page is no answer from the server, pinned or not.
Future<bool> confirmServerIdentity(
  BuildContext context,
  WidgetRef ref,
  Uri server, {
  bool requireSlimServer = false,
}) async {
  final probe = await probeServerIdentity(
    ref,
    server,
    requireSlimServer: requireSlimServer,
  );
  if (!context.mounted) return false;
  return settleServerIdentity(
    context,
    ref,
    server,
    probe,
    reprobe: () =>
        probeServerIdentity(ref, server, requireSlimServer: requireSlimServer),
  );
}

/// The pin half of [confirmServerIdentity], for a [probe] already read.
///
/// A busy answer from a pinned address stops at the busy step until [reprobe] gets a real one.
Future<bool> settleServerIdentity(
  BuildContext context,
  WidgetRef ref,
  Uri server,
  ServerIdentityProbe probe, {
  Future<ServerIdentityProbe> Function()? reprobe,
}) async {
  final keyStore = ref.read(keyStoreProvider);
  final handle = identityHandleFor(server);
  final pinned = await keyStore.read(handle);
  if (pinned == null) {
    ref
        .read(firstContactServersProvider.notifier)
        .update((handles) => {...handles, handle});
  }
  if (probe.answer == IdentityAnswer.busy && pinned != null) {
    if (!context.mounted) return false;
    return _waitOutBusy(context, ref, server, reprobe);
  }
  if (probe.answer == IdentityAnswer.unanswered ||
      probe.answer == IdentityAnswer.busy) {
    return true;
  }
  final identity = probe.identity;

  if (pinned == null) {
    if (identity == null || probe.answer == IdentityAnswer.disproven) {
      return true;
    }
    await keyStore.put(handle, identity.publicKey);
    if (probe.answer == IdentityAnswer.proven) {
      await keyStore.put(identityProofHandleFor(server), identity.publicKey);
    }
    return true;
  }
  if (await holdsPinnedKey(keyStore, server, pinned, probe)) return true;
  if (!context.mounted) return false;
  final presented =
      identity?.publicKey == pinned || probe.answer == IdentityAnswer.disproven
      ? null
      : identity;

  final trusted = await Navigator.of(context).push<bool>(
    fadeThroughRoute<bool>(
      context,
      (context) =>
          ServerIdentityChangedStep(address: server, identity: presented),
    ),
  );

  if (trusted != true) return false;
  // Nothing new to pin when the server proved nothing; the old key stays pinned.
  if (presented != null) await keyStore.put(handle, presented.publicKey);
  return true;
}

/// Offers to ask a busy pinned server again; no secret goes anywhere until it gives a real answer.
Future<bool> _waitOutBusy(
  BuildContext context,
  WidgetRef ref,
  Uri server,
  Future<ServerIdentityProbe> Function()? reprobe,
) async {
  final again = reprobe == null
      ? false
      : await Navigator.of(context).push<bool>(
          fadeThroughRoute<bool>(
            context,
            (context) => ServerBusyStep(address: server),
          ),
        );
  if (again != true || reprobe == null || !context.mounted) return false;
  final probe = await reprobe();
  if (!context.mounted) return false;
  return settleServerIdentity(context, ref, server, probe, reprobe: reprobe);
}

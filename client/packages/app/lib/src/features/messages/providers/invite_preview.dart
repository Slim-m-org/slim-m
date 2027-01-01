// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What an invite link in a message shows: the Space it points at, fetched
/// once per invite for the session through the unauthenticated check route.
///
/// This deployment and servers with a signed-in account load by themselves;
/// any other server waits for a tap (see [inviteMayLoadProvider]).
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../external_link.dart';
import '../../../invite_link.dart';
import '../../../invite_pending.dart';
import '../../../providers/providers.dart';
import '../../../routing/router.dart' show showJoinFlow;
import '../../../server_address_reduction.dart';
import '../../accounts/providers/account.dart' show originOf;
import '../../accounts/providers/account_providers.dart';
import '../../../providers/session_scope.dart';

/// Longest a foreign server may take to answer before the card is dropped.
const inviteEmbedTimeout = Duration(seconds: 8);

/// One invite link: the reduced server and its code.
typedef InviteEmbedKey = ({String origin, String code});

/// Null when the embed must not be drawn, which is also the answer for a failure.
InviteEmbedKey? inviteEmbedKey(({Uri server, String code}) invite) {
  if (invite.code.isEmpty || looksLikeWebAddress(invite.code)) return null;
  if (invite.server.host.isEmpty) return null;
  final origin = originOf(reduceServerAddress(invite.server));
  // An origin that does not read back (an IPv6 literal loses its brackets) cannot be asked.
  final read = Uri.tryParse(origin);
  if (read == null ||
      read.host.toLowerCase() != invite.server.host.toLowerCase()) {
    return null;
  }
  return (origin: origin, code: invite.code);
}

/// The invite links in [urls], in order, deduplicated and capped at [max].
List<InviteEmbedKey> inviteEmbedKeys(Iterable<String> urls, {int max = 2}) {
  final keys = <InviteEmbedKey>[];
  for (final url in urls) {
    final invite = parseInviteLink(url);
    final key = invite == null ? null : inviteEmbedKey(invite);
    if (key != null && !keys.contains(key)) keys.add(key);
    if (keys.length >= max) break;
  }
  return keys;
}

/// A resolved invite: usable with its Space's own words, or not usable.
sealed class InvitePreview {
  const InvitePreview();
}

class UsableInvitePreview extends InvitePreview {
  const UsableInvitePreview(this.community, this.server);
  final api.InviteCommunity community;
  final Uri server;
}

class UnusableInvitePreview extends InvitePreview {
  const UnusableInvitePreview();
}

/// Whether [server] may be asked for a preview: this deployment, or any https one.
///
/// A message is untrusted, so an http address elsewhere (a LAN host, say) is never contacted.
bool mayPreviewFrom(Uri server, Uri home) =>
    server.scheme == 'https' || originOf(server) == originOf(home);

/// The invites the reader asked to see: never stored, and theirs alone.
final shownInvitesProvider = StateProvider<Set<InviteEmbedKey>>((ref) {
  // The next person signed in here has asked for nothing.
  followSession(ref);
  return const {};
});

/// Whether [InviteEmbedKey]'s server may be contacted now.
final inviteMayLoadProvider = Provider.autoDispose.family<bool, InviteEmbedKey>(
  (ref, key) =>
      ref.watch(shownInvitesProvider.select((shown) => shown.contains(key))) ||
      originOf(ref.watch(serverUrlProvider)) == key.origin ||
      ref.watch(inviteEmbedMemberProvider(key.origin)),
);

/// The preview for one invite, cached for one signed-in user once it has been
/// asked for. Errors are cached too, so a dead host is asked once.
final invitePreviewProvider = FutureProvider.autoDispose
    .family<InvitePreview, InviteEmbedKey>((ref, key) async {
      ref.watch(sessionProvider.select((s) => s.tokens?.userId));
      final server = Uri.parse(key.origin);
      if (!mayPreviewFrom(server, ref.read(serverUrlProvider))) {
        throw StateError('Invite embed refused for ${key.origin}');
      }
      if (!ref.watch(inviteMayLoadProvider(key))) {
        throw StateError('Invite embed waits for a tap for ${key.origin}');
      }
      ref.keepAlive();
      final client = ref.read(probeApiProvider)(server);
      try {
        final check = await client
            .checkInvite(key.code)
            .timeout(inviteEmbedTimeout);
        return switch (check) {
          api.InviteUsable(:final community) => UsableInvitePreview(
            community,
            server,
          ),
          _ => const UnusableInvitePreview(),
        };
      } catch (error, stack) {
        api.reportFailure(api.LogTag.auth, 'preview an invite', error, stack);
        rethrow;
      } finally {
        client.close();
      }
    });

/// Whether this app already holds a signed-in account on [origin].
final inviteEmbedMemberProvider = Provider.autoDispose.family<bool, String>((
  ref,
  origin,
) {
  ref.watch(accountsSnapshotProvider);
  final host = ref.watch(accountHostProvider);
  if (host != null) return host.runtimeFor(origin)?.signedIn ?? false;
  return originOf(ref.watch(serverUrlProvider)) == origin &&
      ref.watch(sessionProvider).isSignedIn;
});

/// What the card's button does: the same entry a tapped invite link takes, so every join check still runs.
final inviteEmbedActionProvider =
    Provider<Future<void> Function(Uri server, String code)>(
      (ref) => (server, code) async {
        final host = ref.read(accountHostProvider);
        if (host == null) return;
        await openInvite(host, (
          server: server,
          code: code,
        ), showJoin: showJoinFlow);
      },
    );

/// Opens a link somebody wrote: an invite in this app where it can be, anything else in the browser.
void openWrittenLink(WidgetRef ref, String url) {
  if (!_openInviteHere(ref, url)) unawaited(openExternalHttpUrl(url));
}

/// Opens [url] in this app if it is an invite to a server known to be a Space; false leaves it to the browser.
///
/// Other services shape their invites the same way, so the address alone is no proof:
/// there has to be an account here, or a card that has already shown the Space.
/// The web client always leaves it, because the invite's page offers the app and the web.
bool _openInviteHere(WidgetRef ref, String url) {
  final invite = kIsWeb ? null : parseInviteLink(url);
  final key = invite == null ? null : inviteEmbedKey(invite);
  if (key == null) return false;
  final isSpace =
      ref.read(inviteEmbedMemberProvider(key.origin)) ||
      (ref.read(inviteMayLoadProvider(key)) &&
          ref.read(invitePreviewProvider(key)).valueOrNull
              is UsableInvitePreview);
  if (!isSpace) return false;
  unawaited(
    ref.read(inviteEmbedActionProvider)(Uri.parse(key.origin), key.code),
  );
  return true;
}

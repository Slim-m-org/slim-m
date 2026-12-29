// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The last non-voice conversation the shell showed, so hanging up a phone
/// call has somewhere to land that is not the voice channel's own screen.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../providers/session_scope.dart';

/// Null until a text channel or DM has been shown this session.
final lastTextChannelProvider = StateProvider<String?>((ref) {
  followSession(ref);
  return null;
});

/// The text channel shown before [lastTextChannelProvider], for when the last
/// one is the very channel that just went away.
final previousTextChannelProvider = StateProvider<String?>((ref) {
  followSession(ref);
  return null;
});

/// Channels deleted this session, by id, with the name they had, so a screen
/// still showing one can leave with a word about why.
final deletedChannelsProvider = StateProvider<Map<String, String>>((ref) {
  followSession(ref);
  return const {};
});

/// The deleted ids in [deletedChannelsProvider] that were group DMs, which are not "#" channels.
final deletedGroupDmsProvider = StateProvider<Set<String>>((ref) {
  followSession(ref);
  return const {};
});

/// Channels whose access was taken away this session, by id with their name,
/// so a screen still showing one leaves saying so rather than as not found.
final lostChannelsProvider = StateProvider<Map<String, String>>((ref) {
  followSession(ref);
  return const {};
});

/// The channel the screen went to by itself because the open one went away, until it is left.
/// Its composer takes no caret: whoever was still typing would write the rest of it here.
final forcedChannelProvider = StateProvider<String?>((ref) {
  followSession(ref);
  return null;
});

/// Where to go when a channel disappears from under the screen: [last], else [previous],
/// never one in [gone], so two deleted channels cannot send the screen back and forth.
String? fallbackChannel({
  required String? last,
  required String? previous,
  required Set<String> gone,
}) {
  if (last != null && !gone.contains(last)) return last;
  if (previous != null && !gone.contains(previous)) return previous;
  return null;
}

/// Temporary rooms (decision 0065) removed this session, so a screen still
/// showing one can leave for [lastTextChannelProvider] instead of reading as
/// a channel that was never found.
final removedRoomsProvider = StateProvider<Set<String>>((ref) {
  followSession(ref);
  return const {};
});

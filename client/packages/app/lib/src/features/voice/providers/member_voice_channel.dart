// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which voice channel a member is in, for the chip on their row and card.
/// Reads `voiceRosterProvider` for every voice channel in the local store (polled while a member list is on screen) and the live session, since a chip cannot know without asking them all.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart' show Channel, ChannelKinds;
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import '../../../providers/providers.dart';
import 'voice_flags.dart';
import 'voice_roster.dart';

final visibleVoiceChannelsProvider = StreamProvider.autoDispose<List<Channel>>((
  ref,
) {
  final store = ref.watch(storeProvider).valueOrNull;
  if (store == null) return const Stream.empty();
  return store.watchChannels().map(
    (all) => all.where((c) => c.hostsCall).toList(growable: false),
  );
});

typedef _Seat = ({Channel channel, bool isDeafened});

final _seatByMemberProvider = Provider.autoDispose<Map<String, _Seat>>((ref) {
  final (state, joinedId) = ref.watch(
    voiceFlagsProvider.select((f) => (f.state, f.channelId)),
  );
  final live = state == VoiceSessionState.connected;
  final byMember = <String, _Seat>{};
  for (final channel
      in ref.watch(visibleVoiceChannelsProvider).valueOrNull ??
          const <Channel>[]) {
    final Iterable<(String, bool)> members;
    if (live && channel.id == joinedId) {
      members = ref
          .watch(voiceParticipantsProvider)
          .map((p) => (p.identity, p.isDeafened));
    } else {
      final roster = ref
          .watch(currentVoiceRosterProvider(channel.id))
          .valueOrNull;
      final self = ref.watch(voiceSelfElsewhereProvider(channel.id));
      members = [?self, ...?roster].map((p) => (p.userId, p.isDeafened));
    }
    for (final (id, isDeafened) in members) {
      byMember.putIfAbsent(
        id,
        () => (channel: channel, isDeafened: isDeafened),
      );
    }
  }
  return byMember;
});

/// The voice channel [userId] is in right now, or null.
final memberVoiceChannelProvider = Provider.autoDispose
    .family<Channel?, String>(
      (ref, userId) =>
          ref.watch(_seatByMemberProvider.select((m) => m[userId]?.channel)),
    );

/// Whether [userId] is in a call and not deafened there; only worth saying of a bot.
final memberHearsCallProvider = Provider.autoDispose.family<bool, String>(
  (ref, userId) => ref.watch(
    _seatByMemberProvider.select((m) => m[userId]?.isDeafened == false),
  ),
);

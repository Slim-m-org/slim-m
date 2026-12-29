// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose hands are up in the connected call, in the order they went up.
library;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../permissions.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../../channels/providers/channel_permissions.dart';
import 'voice_flags.dart';

/// First raised first. The server's clock decides, and equal times go by identity, so every device agrees.
List<VoiceParticipant> raisedHandsOf(List<VoiceParticipant> people) =>
    [
      for (final person in people)
        if (person.handRaised) person,
    ]..sort((a, b) {
      final byTime = a.handRaisedAt!.compareTo(b.handRaisedAt!);
      return byTime != 0 ? byTime : a.identity.compareTo(b.identity);
    });

/// The people themselves, for the list; a change in anything about one of them redraws it.
final raisedHandsProvider = Provider.autoDispose<List<VoiceParticipant>>(
  (ref) => raisedHandsOf(ref.watch(voiceParticipantsProvider)),
);

/// Their identities alone, so speaking and mutes never redraw what only counts the hands.
final raisedHandOrderProvider = Provider.autoDispose<_HandOrder>(
  (ref) => _HandOrder([
    for (final person in ref.watch(raisedHandsProvider)) person.identity,
  ]),
);

class _HandOrder {
  const _HandOrder(this.identities);

  final List<String> identities;

  int get count => identities.length;

  /// 1 for the first hand up; null for somebody whose hand is down.
  int? placeOf(String identity) {
    final index = identities.indexOf(identity);
    return index < 0 ? null : index + 1;
  }

  @override
  bool operator ==(Object other) =>
      other is _HandOrder && listEquals(other.identities, identities);

  @override
  int get hashCode => Object.hashAll(identities);
}

/// Whether this device's own hand is up.
final ownHandRaisedProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(
    voiceParticipantsProvider.select(
      (people) => people.any((p) => p.isLocal && p.handRaised),
    ),
  ),
);

/// Whether [channelId]'s call has raised hands: a server that knows them, and more than two people it could be for.
final handsOfferedProvider = Provider.autoDispose.family<bool, String>((
  ref,
  channelId,
) {
  final known = ref.watch(
    serverInfoProvider.select(
      (info) => info.valueOrNull?.supportsRaisedHands ?? false,
    ),
  );
  if (!known) return false;
  return ref.watch(
    channelByIdProvider(channelId).select((channel) {
      final row = channel.valueOrNull;
      return row == null || row.kind != 'dm' || row.isGroupDm;
    }),
  );
});

/// Whoever may mute others may lower their hands.
final mayLowerHandsProvider = Provider.autoDispose.family<bool, String>(
  (ref, channelId) => ref
      .watch(myChannelPermissionsProvider(channelId))
      .hasPermission(Perm.kickMembers),
);

class RaisedHandActions {
  const RaisedHandActions(this._api);

  final api.SlimmApi _api;

  Future<void> setOwn(String channelId, {required bool raised}) =>
      _logged(_api.setHandRaised(channelId, raised: raised));

  Future<void> lower(String channelId, String userId) =>
      _logged(_api.lowerHand(channelId, userId));

  Future<void> lowerAll(String channelId) =>
      _logged(_api.lowerAllHands(channelId));

  Future<void> _logged(Future<void> call) async {
    try {
      await call;
    } catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.voice,
        'Could not change a raised hand',
        error,
        stack,
      );
    }
  }
}

final raisedHandActionsProvider = Provider<RaisedHandActions>(
  (ref) => RaisedHandActions(ref.watch(apiProvider)),
);

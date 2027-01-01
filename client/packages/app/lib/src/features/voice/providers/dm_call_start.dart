// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Starting a DM call from anywhere: the channel header's call button and a
/// member's Call action share it, so both ring the same way.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../routing/call_press.dart';
import '../../../routing/router.dart';
import '../../../routing/routes.dart';

import 'dm_call.dart';
import 'dm_call_activity.dart';
import 'dm_call_ring_controller.dart';
import 'voice_controller.dart';

/// Opens [channelId]'s call pane and rings the other person, unless this
/// device is already in (or joining) that call, where reopening the pane must
/// not ring a second time, or someone is already in it, so this joins it.
void startDmCall(T Function<T>(ProviderListenable<T>) read, String channelId) {
  final startingFresh = read(voiceControllerProvider).channelId != channelId;
  final callIsLive = read(dmCallActivityProvider)[channelId] ?? false;
  // A press on Call is never the stale rejoin VoiceState.rejoinGuardWindow holds back.
  if (startingFresh) {
    read(voiceControllerProvider.notifier).forgetJustLeft(channelId);
  }
  read(dmCallOpenProvider.notifier).state = channelId;
  final press = CallPress();
  // The pane opens in place, so the press is put where the call screen looks for it.
  if (startingFresh) {
    read(routerProvider).go(Routes.channel(channelId), extra: press);
  }
  if (startingFresh && !callIsLive) {
    unawaited(_ring(read, channelId, press));
  }
}

/// With nobody to ring, the end can be back before the page has joined, so there is no call to hang up yet.
Future<void> _ring(
  T Function<T>(ProviderListenable<T>) read,
  String channelId,
  CallPress press,
) async {
  final rings = read(dmCallRingControllerProvider.notifier);
  await rings.startOutgoingRing(channelId);
  if (!rings.mounted) return;
  press.isOver =
      read(dmCallRingControllerProvider).endedUnansweredIn(channelId) != null;
}

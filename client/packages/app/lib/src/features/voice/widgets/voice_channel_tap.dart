// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether tapping a voice channel row should explicitly ask
/// [VoiceController] to (re)join, rather than leaving it to
/// `VoiceScreen`'s own arrival-triggered auto-join.
///
/// `VoiceScreen` auto-joins only on a genuinely fresh arrival
/// (`voice_screen.dart`'s own doc comment), and its "already attempted"
/// guard resets only when the channel id it is showing changes - never on a
/// rebuild that leaves the id the same, since most such rebuilds are
/// incidental (an unrelated channel renamed elsewhere) rather than a real
/// return visit, and resetting on every one of those would silently
/// reconnect a call the caller had explicitly left. That leaves a real gap:
/// re-clicking the exact channel already open, after hanging up or a failed
/// join, is indistinguishable from an incidental rebuild to `VoiceScreen`
/// itself, so it never re-attempts and the caller is stuck looking at the
/// rejoin screen - which reads exactly like the join lobby this client no
/// longer has. A tap is unambiguous intent in a way a rebuild is not, so the
/// row asks directly instead of depending on one.
library;

import '../../../routing/call_press.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_rtc/rtc.dart';

import '../providers/join_press.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_elsewhere.dart';
import '../providers/voice_flags.dart';
import '../providers/transcription_notice.dart';
import '../../../routing/routes.dart';

/// What opening a voice channel from the rail does: navigate, then rejoin on
/// a re-click. Kept in one place so a re-click on the open voice channel
/// behaves the same wherever it is reached from.
void openVoiceChannel(
  BuildContext context,
  ProviderContainer container,
  String channelId, {
  required bool alreadySelected,
}) {
  final router = GoRouter.of(context);
  // Leaving its open chat or its details is a fresh arrival, which VoiceScreen joins itself.
  final uri = router.routerDelegate.currentConfiguration.uri;
  final looking = Routes.opensChat(uri) || Routes.opensDetails(uri);
  router.go(Routes.channel(channelId), extra: CallPress());
  // The drawer closes by itself only when another channel is picked.
  if (alreadySelected) Scaffold.maybeOf(context)?.closeDrawer();
  if (voiceChannelTapShouldRejoin(
    voice: container.read(voiceFlagsProvider),
    channelId: channelId,
    alreadySelected: alreadySelected && !looking,
  )) {
    unawaited(_rejoinOrAsk(container, channelId));
  }
}

Future<void> _rejoinOrAsk(ProviderContainer container, String channelId) async {
  final press = JoinPress();
  // The one-time transcription notice needs a screen to show on, so a due notice goes through the open voice screen.
  final noticeDue = await container
      .read(transcriptionNoticeActionsProvider)
      .isDue();
  final elsewhere = noticeDue
      ? null
      : await container.read(voiceElsewhereCheckProvider)(channelId);
  // Only the open page knows whether the person still looks at it, so after a wait the join is its to make.
  if (!noticeDue && elsewhere == null && press.isFresh) {
    // A call that came up while this was checking wins over the tap.
    final voice = container.read(voiceFlagsProvider);
    if (voice.inCallStageFor(channelId) ||
        callBusyElsewhere(voice, channelId)) {
      return;
    }
    await container.read(voiceControllerProvider.notifier).join(channelId);
    return;
  }
  final last = container.read(voiceRejoinRequestProvider);
  container.read(voiceRejoinRequestProvider.notifier).state = (
    channelId: channelId,
    n: (last?.n ?? 0) + 1,
    press: press,
  );
}

/// [alreadySelected] is whether this row's channel was already the one on
/// screen the instant it was tapped - a re-click, not a fresh navigation
/// elsewhere, which `VoiceScreen`'s own auto-join already covers and this
/// must not duplicate into a redundant second join.
///
/// Takes [VoiceFlags], not the full state: every field this reads
/// (`channelId`, `state`, `joining`) already lives there, and the roster has
/// nothing to say about whether a re-click should rejoin.
///
/// A call live in another channel is left to `VoiceScreen`'s switch prompt,
/// since joining here would hang it up without asking.
bool voiceChannelTapShouldRejoin({
  required VoiceFlags voice,
  required String channelId,
  required bool alreadySelected,
}) {
  if (!alreadySelected) return false;
  final live =
      voice.state == VoiceSessionState.connected ||
      voice.state == VoiceSessionState.connecting ||
      voice.joining;
  if (voice.channelId != channelId) return voice.channelId == null || !live;
  return !live;
}

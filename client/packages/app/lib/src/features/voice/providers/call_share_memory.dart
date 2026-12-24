// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a call's screen share remembers, shared by every control that can start one.
///
/// The call screen and the rail's call bar each run their own share flow, so the
/// last source and the one-request-at-a-time guard live here, scoped to the call.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart'
    show ScreenShareSource, ShareSurface, VoiceParticipant, localShareSurface;

import 'voice_flags.dart';
import 'voice_screen_share.dart' show sourceAsPicked;

class CallShareMemory {
  const CallShareMemory({
    this.channelId,
    this.lastSourceId,
    this.lastSource,
    this.inFlight = false,
  });

  /// The call this record belongs to; a record for another call reads as empty.
  final String? channelId;

  /// Preselected, never silently reused, the next time the source picker opens.
  final String? lastSourceId;
  final ScreenShareSource? lastSource;

  /// A start is mid-flight, so a second tap from any control is ignored.
  final bool inFlight;

  CallShareMemory copyWith({
    String? channelId,
    String? lastSourceId,
    ScreenShareSource? lastSource,
    bool? inFlight,
  }) => CallShareMemory(
    channelId: channelId ?? this.channelId,
    lastSourceId: lastSourceId ?? this.lastSourceId,
    lastSource: lastSource ?? this.lastSource,
    inFlight: inFlight ?? this.inFlight,
  );
}

class CallShareMemoryController extends Notifier<CallShareMemory> {
  @override
  CallShareMemory build() {
    localShareSurface.addListener(_onPortalChoice);
    ref.onDispose(() => localShareSurface.removeListener(_onPortalChoice));
    return const CallShareMemory();
  }

  void _onPortalChoice() => state = state.copyWith(
    lastSource: sourceAsPicked(state.lastSource, localShareSurface.value),
  );

  CallShareMemory _for(String? channelId) => state.channelId == channelId
      ? state
      : CallShareMemory(channelId: channelId);

  void begin(String? channelId) =>
      state = _for(channelId).copyWith(inFlight: true);

  void end() => state = state.copyWith(inFlight: false);

  void remember(String? channelId, {String? id, ScreenShareSource? source}) =>
      state = _for(channelId).copyWith(lastSourceId: id, lastSource: source);
}

final callShareMemoryProvider =
    NotifierProvider<CallShareMemoryController, CallShareMemory>(
      CallShareMemoryController.new,
    );

/// What this call's local share captures, or null when unknown (read as a screen).
final localShareSourceProvider = Provider<ScreenShareSource?>((ref) {
  final channelId = ref.watch(voiceFlagsProvider.select((v) => v.channelId));
  final record = ref.watch(callShareMemoryProvider);
  return record.channelId == channelId ? record.lastSource : null;
});

/// How the sharer's own tile names [source]: "your screen", "a window" or "an application".
String localShareSubject(ScreenShareSource? source) {
  if (source == null) return 'your screen';
  if (source.isWindow) return 'a window';
  if (source.isApplication) return 'an application';
  return 'your screen';
}

/// The short name for the sharer's own stream, as in a full screen header.
String localShareNoun(ScreenShareSource? source) {
  if (source == null) return 'Your screen';
  if (source.isWindow) return 'Your window';
  if (source.isApplication) return 'Your application';
  return 'Your screen';
}

/// How a viewer's surfaces name someone else's share: "Ada's screen", "Ada's window" or "Ada's app".
String remoteShareLabel(String name, ShareSurface surface) =>
    "$name's ${surface.noun}";

/// [remoteShareLabel] for [p].
String participantShareLabel(VoiceParticipant p) =>
    remoteShareLabel(p.name, p.shareSurface);

/// What [identity]'s running share captures.
final shareSurfaceProvider = Provider.family<ShareSurface, String>(
  (ref, identity) => ref.watch(
    voiceParticipantsProvider.select(
      (people) =>
          people
              .where((p) => p.identity == identity)
              .firstOrNull
              ?.shareSurface ??
          ShareSurface.screen,
    ),
  ),
);

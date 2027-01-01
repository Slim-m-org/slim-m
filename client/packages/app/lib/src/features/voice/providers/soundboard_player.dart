// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Plays a clip when the server says someone in this call played it.
///
/// The decision to stay silent is all here: not in that call, deafened, the
/// "Soundboard sounds" switch off, or the player silenced for this listener.
/// The player's own per-person volume and the soundboard volume scale the clip,
/// whose own volume is what the two scale.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_rtc/rtc.dart' show perceptualParticipantGain;

import '../../../audio/sound_clip_player.dart';
import '../../../providers/live_events.dart';
import 'soundboard_clips.dart';
import 'soundboard_settings.dart';
import 'voice_controller.dart';

class SoundboardPlayer {
  SoundboardPlayer(this._ref) {
    final sub = _ref.read(liveEventsProvider).listen(_onEvent);
    _ref.onDispose(() => unawaited(sub.cancel()));
  }

  final Ref _ref;

  void _onEvent(api.ServerEvent event) {
    if (event is! api.SoundboardPlayed) return;
    final voice = _ref.read(voiceControllerProvider);
    if (voice.channelId != event.channelId || voice.deafened) return;
    if (!_ref.read(soundboardSoundsProvider)) return;
    final controller = _ref.read(voiceControllerProvider.notifier);
    if (controller.isLocallyMuted(event.playerId)) return;
    final volume =
        perceptualParticipantGain(
          controller.volumes.volumeFor(event.playerId),
        ) *
        perceptualParticipantGain(_ref.read(soundboardVolumeProvider));
    unawaited(
      _play(
        event,
        volume.clamp(0.0, 1.0),
        generation: controller.callGeneration,
      ),
    );
  }

  Future<void> _play(
    api.SoundboardPlayed event,
    double volume, {
    required int generation,
  }) async {
    final clipId = event.clipId;
    final failed = _ref.read(failedClipProvider.notifier);
    failed.state = null;
    var wasLoaded = false;
    try {
      // Asked for first, so that the volume below costs no second wait.
      final loading = _ref.read(soundClipAudioProvider(clipId).future)
        ..ignore();
      final own = await _ownVolume(clipId);
      final audio = await loading;
      wasLoaded = true;
      if (!_stillInCall(event.channelId, generation)) return;
      await _ref
          .read(soundClipPlayerProvider)
          .play(audio.bytes, mimeType: audio.contentType, volume: volume * own);
    } on Object catch (error, stack) {
      failed.state = (id: clipId, wasLoaded: wasLoaded);
      // A failed fetch must not stay cached, or this clip is silent until the app restarts.
      _ref.invalidate(soundClipAudioProvider(clipId));
      // Someone pressed a clip and heard nothing, so the sent debug log must show why.
      api.AppLog.warning(
        api.LogTag.voice,
        'A soundboard clip could not play',
        error: error,
        stack: stack,
      );
    }
  }

  /// A list that cannot be read fails the clip: one that is quiet by itself must not blare.
  Future<double> _ownVolume(String clipId) async {
    final known = await _volumes();
    if (known[clipId] case final volume?) return volume;
    _ref.invalidate(soundClipVolumesProvider);
    return (await _volumes())[clipId] ?? 1;
  }

  Future<Map<String, double>> _volumes() async {
    try {
      return await _ref.read(soundClipVolumesProvider.future);
    } on Object {
      _ref.invalidate(soundClipVolumesProvider);
      rethrow;
    }
  }

  /// A slow download must not play into a call that ended or a listener who deafened meanwhile.
  bool _stillInCall(String channelId, int generation) {
    final voice = _ref.read(voiceControllerProvider);
    final controller = _ref.read(voiceControllerProvider.notifier);
    return voice.channelId == channelId &&
        !voice.deafened &&
        controller.callGeneration == generation;
  }
}

/// Watched from the account services so it lives for the session.
final soundboardPlayerProvider = Provider<SoundboardPlayer>(
  SoundboardPlayer.new,
);

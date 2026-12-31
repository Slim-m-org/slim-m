// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The published microphone track as the session sees it, a seam so tests can
/// drive capture restarts without a native audio stack behind livekit.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogLevel, LogTag;

import 'held_capture.dart';
import 'mic_pre_open.dart';
import 'mic_recovery.dart' show senderLevelToDb;
import 'replaced_captures.dart';
import 'restart_wait.dart';

/// Keeps one microphone published: a second one, left by a recovery that ran
/// while a full restart was still republishing, is removed as soon as it lands.
abstract interface class MicPort {
  /// Whether a microphone track has been published.
  bool get hasTrack;

  /// Whether that track is published and not muted.
  bool get open;

  /// Calls take effect in the order they are made; livekit's publish queue keeps that order.
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options);

  /// The capture's level in dBFS from the sender's own stats, or null when the
  /// platform reports none; only exact digital silence reads as the floor.
  Future<double?> senderLevelDb();

  /// Seconds of audio the capture has produced so far, from the media source's
  /// own counter; it stops moving when frames stop, whatever the level says.
  Future<double?> capturedSeconds();

  /// Stops the capture of the muted track, keeping it published so an unmute
  /// can reopen it.
  Future<void> release();

  /// Opens the capture, or reopens a released one, and leaves it silent and
  /// published as muted until the next unmute.
  Future<void> reopenMuted(lk.AudioCaptureOptions options);

  /// Reopens the capture with [options].
  Future<void> restart(lk.AudioCaptureOptions options);

  /// Makes [options] what the track's next reopen, such as a device switch,
  /// uses.
  void adoptOptions(lk.AudioCaptureOptions options);

  /// Fires when the published track ended or was unpublished by something
  /// other than [discard].
  Stream<void> get lost;

  /// Hands the port every room event, so it can tell when the track is lost.
  void onRoomEvent(lk.RoomEvent event);

  /// Unpublishes the track without announcing it as a loss, so a fresh one
  /// can take its place.
  Future<void> discard();

  /// Stops a microphone track livekit left capturing with no publication, as a
  /// failed republish after a full restart does; run when the call ends.
  Future<void> stopUnpublished();
}

/// A port that silences its capture ahead of the mute itself.
abstract interface class SilencingMic {
  /// Gives the microphone its sound back after a mute that failed.
  void restoreSound();
}

/// Publishes [track] so no sound leaves before the mute lands: livekit's `disable()` does nothing until `start()` ran, and publishing starts the track, so the platform track is silenced directly.
@visibleForTesting
Future<void> publishAudioTrackMuted(
  lk.LocalAudioTrack track,
  Future<Object?> Function(lk.LocalAudioTrack track) publish,
) async {
  track.mediaStreamTrack.enabled = false;
  try {
    await publish(track);
  } catch (_) {
    await track.stop();
    rethrow;
  }
  await track.mute(stopOnMute: false);
}

class LiveKitMicPort implements MicPort, SilencingMic, MicPreOpen {
  LiveKitMicPort(
    this._room, {
    ReplacedCaptures? replaced,
    PreOpenedMic? preOpened,
  })  : _replaced = replaced ?? ReplacedCaptures(),
        _preOpened = preOpened ?? PreOpenedMic();

  final lk.Room? Function() _room;
  final PreOpenedMic _preOpened;

  /// The capture opened ahead that is on its way into the call, with no publication yet.
  lk.LocalAudioTrack? _sending;

  /// Where the captures a swap replaced wait for the call to end.
  final ReplacedCaptures _replaced;
  final _lost = StreamController<void>.broadcast();

  @override
  Stream<void> get lost => _lost.stream;

  /// The full restart under way, whose republish still needs the track that has no publication.
  late final _restart = RestartWait(rebuilding: () {
    // ignore: invalid_use_of_internal_member
    final engine = _room()?.engine;
    if (engine == null || engine.isClosed) return false;
    // Between two attempts only the request for the next one is set.
    return engine.isFullReconnectInProgress || engine.fullReconnectOnNext;
  });

  @override
  void onRoomEvent(lk.RoomEvent event) {
    _restart.onRoomEvent(event);
    if (event is lk.RoomDisconnectedEvent) dropAhead();
    if (event is lk.LocalTrackUnpublishedEvent &&
        event.publication.source == lk.TrackSource.microphone) {
      _lost.add(null);
    }
    if (event is lk.LocalTrackPublishedEvent &&
        event.publication.source == lk.TrackSource.microphone) {
      final track = event.publication.track;
      if (track is lk.LocalAudioTrack) unawaited(_adopt(track));
      unawaited(_dropDuplicates());
    }
  }

  /// The microphone track last seen published, kept so one a failed republish
  /// leaves with no publication can still be stopped.
  lk.LocalAudioTrack? _lastTrack;

  /// Follows the newly published [track], stopping one it replaced that
  /// livekit left capturing.
  Future<void> _adopt(lk.LocalAudioTrack track) async {
    if (_lastTrack != track) await stopUnpublished();
    _lastTrack = _publication?.track ?? track;
  }

  /// Called ahead of whatever makes livekit let go of [track]'s capture.
  void _hold(lk.LocalAudioTrack? track) {
    if (track != null) holdCapture(track, _replaced);
  }

  @override
  Future<void> stopUnpublished() async {
    final track = _lastTrack;
    // One on its way into the call is not stray: an older call's teardown may still end beside it.
    if (track == null || track == _sending) return;
    if (_publications.any((p) => p.track == track)) return;
    _lastTrack = null;
    AppLog.at(LogLevel.warning, LogTag.voice,
        'Stopping a microphone left capturing with no publication');
    _hold(track);
    await track.stop();
  }

  /// Counts the [setEnabled] calls, so a finished one can tell a later ask stands.
  int _asks = 0;

  /// Silences every capture now: livekit's own mute waits behind a republish, and finds nothing to mute before it.
  void _silence() {
    for (final track in {_lastTrack, ..._publications.map((p) => p.track)}) {
      track?.mediaStreamTrack.enabled = false;
    }
  }

  @override
  void restoreSound() => _unsilence();

  /// Takes a [_silence] back where livekit never muted the track, so its own unmute changed nothing.
  void _unsilence() {
    for (final publication in _publications) {
      final track = publication.track;
      if (track != null && !track.muted) track.mediaStreamTrack.enabled = true;
    }
  }

  /// Keeps the publication livekit's own lookups return, so every later mute reaches the one left.
  Future<void> _dropDuplicates() async {
    final extras = _publications.skip(1).toList();
    if (extras.isEmpty) return;
    AppLog.at(LogLevel.warning, LogTag.voice,
        'A second microphone was published; removing it');
    try {
      for (final extra in extras) {
        _hold(extra.track);
        await _room()
            ?.localParticipant
            ?.removePublishedTrack(extra.sid, notify: false);
      }
    } on Object catch (e, stack) {
      AppLog.swallowed(
          LogTag.voice, 'Could not remove a second microphone', e, stack);
    }
  }

  @override
  Future<void> discard() async {
    await stopUnpublished();
    for (final publication in _publications) {
      if (publication.track == _lastTrack) _lastTrack = null;
      _hold(publication.track);
      await _room()
          ?.localParticipant
          ?.removePublishedTrack(publication.sid, notify: false);
    }
  }

  /// Every microphone publication: a restart's republish racing a recovery can leave two.
  List<lk.LocalTrackPublication<lk.LocalAudioTrack>> get _publications => [
        for (final p in _room()?.localParticipant?.audioTrackPublications ??
            const <lk.LocalTrackPublication<lk.LocalAudioTrack>>[])
          if (p.source == lk.TrackSource.microphone) p,
      ];

  lk.LocalTrackPublication<lk.LocalAudioTrack>? get _publication =>
      _publications.firstOrNull;

  @override
  bool get hasTrack => _publications.isNotEmpty;

  @override
  bool get open => _publications.any((p) => !p.muted);

  @override
  Future<void> release() async {
    for (final publication in _publications) {
      final track = publication.track;
      _hold(track);
      await track?.stop();
      // livekit leaves a processor's output running after stop; a restart sets it up again.
      await track?.processor?.destroy();
    }
    await stopUnpublished();
    if (!recordsUntilToldToStop) return;
    try {
      await _nativeChannel
          .invokeMethod<void>('stopLocalRecording', <String, dynamic>{});
    } on Object catch (e) {
      AppLog.swallowed(
          LogTag.voice, 'Could not stop native recording', e, null);
    }
  }

  /// livekit_client starts the device recording itself on these platforms
  /// and only a stop call ends it, whatever happens to the track.
  static bool get recordsUntilToldToStop =>
      lk.lkPlatformSupportsExplicitAudioRecordingStart();

  static const _nativeChannel = MethodChannel('livekit_client');

  @override
  Future<void> reopenMuted(lk.AudioCaptureOptions options) async {
    final track = _publication?.track;
    if (track == null) return _publishMuted(options);
    _hold(track);
    await track.restartTrack(options);
    await track.disable();
  }

  Future<void> _publishMuted(lk.AudioCaptureOptions options) async {
    final participant = _room()?.localParticipant;
    if (participant == null) return;
    final track = await lk.LocalAudioTrack.create(options);
    await publishAudioTrackMuted(track, participant.publishAudioTrack);
  }

  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) async {
    final ask = ++_asks;
    if (!enabled) {
      _silence();
      // Before the first await, so a publish still waiting for its capture sees the mute.
      _preOpened.drop();
      if (_restart.awaited) await _restart.giveUp();
    } else if (!hasTrack && _restart.pending) {
      final goesOn = await _restart.wait();
      if (!goesOn || ask != _asks) return;
    }
    if (enabled && options != null && options.stopAudioCaptureOnMute) {
      // The reopen uses the track's own options, so they must be current.
      adoptOptions(options);
    }
    // A fresh publish opens a new capture, so an orphaned one must not keep running beside it.
    if (enabled && !hasTrack && !_restart.running) await stopUnpublished();
    if (!enabled && (options?.stopAudioCaptureOnMute ?? true)) {
      _publications.map((p) => p.track).forEach(_hold);
    }
    final participant = _room()?.localParticipant;
    if (participant != null &&
        enabled &&
        !hasTrack &&
        options != null &&
        _preOpened.holds(options)) {
      await _publishPreOpened(participant);
    } else {
      await participant?.setMicrophoneEnabled(
        enabled,
        audioCaptureOptions: options,
      );
    }
    // A later ask is already behind this one in livekit's queue, and must not be undone here.
    if (ask != _asks) return;
    if (enabled) return _unsilence();
    // livekit mutes only the first microphone publication it finds.
    for (final publication in _publications) {
      await publication.mute(
        stopOnMute: options?.stopAudioCaptureOnMute ?? true,
      );
    }
  }

  Future<void> _publishPreOpened(lk.LocalParticipant participant) async {
    final track = await _preOpened.take();
    // Null: a mute or a hang-up dropped it, and opening another would undo that.
    if (track == null) return;
    // From here a mute silences it and the end of the call stops it, like a published one.
    _lastTrack = track;
    _sending = track;
    try {
      await participant.publishAudioTrack(track);
    } on Object catch (e, stack) {
      // Dropped with its call, whose end stopped it; the next call may have a capture of its own by now.
      if (_sending != track) {
        return AppLog.swallowed(
            LogTag.voice, 'A publish its call did not wait for', e, stack);
      }
      _sending = null;
      await stopUnpublished();
      rethrow;
    } finally {
      if (_sending == track) _sending = null;
    }
  }

  @override
  void openAhead(lk.AudioCaptureOptions options) => _preOpened.open(options);

  @override
  void dropAhead() {
    _preOpened.drop();
    if (_sending == null) return;
    _sending = null;
    unawaited(stopUnpublished());
  }

  @override
  Future<double?> senderLevelDb() async {
    final stats = await _publication?.track?.getSenderStats();
    final level = stats?.audioSourceStats?.audioLevel;
    return level == null ? null : senderLevelToDb(level.toDouble());
  }

  @override
  Future<double?> capturedSeconds() async {
    final stats = await _publication?.track?.getSenderStats();
    return stats?.audioSourceStats?.totalSamplesDuration?.toDouble();
  }

  @override
  Future<void> restart(lk.AudioCaptureOptions options) async {
    final track = _publication?.track;
    _hold(track);
    await track?.restartTrack(options);
    // A reopened capture starts live, whatever the mute that landed meanwhile said.
    if (track != null && track.muted) await track.disable();
  }

  @override
  void adoptOptions(lk.AudioCaptureOptions options) {
    _publication?.track?.currentOptions = options;
  }
}

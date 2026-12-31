// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The screen-share half of a voice session, apart from the call lifecycle.
library;

import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/widgets.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStream;
import 'package:livekit_client/livekit_client.dart' as lk;

import 'broadcast_bridge.dart';
import 'browser_share_surface.dart';
import 'desktop_sources.dart';
import 'portal_share_choice.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag, reportFailure;

import 'readable_failure.dart';
import 'screen_share.dart';
import 'screen_share_audio_mute.dart';
import 'screen_share_control.dart';
import 'screen_share_high_fps.dart';
import 'screen_share_local.dart';
import 'screen_share_pause.dart';
import 'screen_share_source_watch.dart';
import 'screen_share_publish.dart';
import 'screen_share_size_watch.dart';
import 'screen_share_source_size.dart';
import 'screen_share_watch.dart';
import 'screen_share_view.dart';
import 'video_codec_selector.dart';
import 'share_audio_isolation.dart';
import 'voice_roster_snapshot.dart';

/// Runs [run]; a failure is reported, handed to [noteError], and answered with
/// [fallback] so a picker or toggle never throws into the UI.
Future<T> runReported<T>(
  String action,
  T fallback,
  Future<T> Function() run,
  void Function(Object error) noteError,
) async {
  try {
    return await run();
  } catch (e, stack) {
    reportFailure(LogTag.voice, action, e, stack);
    noteError(e);
    return fallback;
  }
}

/// What a [VoiceScreenShare] needs from the session that owns it.
class VoiceScreenShareHost {
  const VoiceScreenShareHost({
    required this.room,
    required this.noteError,
    required this.refresh,
    required this.reported,
    required this.mayPublish,
  });

  final lk.Room? Function() room;
  final void Function(Object error) noteError;
  final void Function() refresh;
  final Future<T> Function<T>(
      String action, T fallback, Future<T> Function() run) reported;

  /// Whether the SFU lets this client publish at all.
  final bool Function() mayPublish;
}

/// The cause of a camera or share refused because the call is listen-only.
class PublishNotAllowed implements Exception, ReadableFailure {
  const PublishNotAllowed();

  @override
  String toString() => 'You do not have permission to speak in this channel.';
}

/// Starts, stops, watches and mutes the local share on the session's room.
class VoiceScreenShare {
  VoiceScreenShare(
    this.host, {
    required BroadcastBridge broadcast,
    required this.desktopSources,
    required ShareAudioIsolation isolation,
    required this.codec,
    @visibleForTesting bool Function()? isWindows,
    Duration pauseGrace = const Duration(seconds: 1),
  }) : control = ScreenShareControl(broadcast, isolation: isolation) {
    watch = ScreenShareWatch(
      participant: () => host.room()?.localParticipant,
      apply: _apply,
      isWindows: isWindows,
      ownWindowHidden: () => windowHidden,
    );
    sourceWatch = ShareSourceWatch(
      captureErrors: () => desktopSources.captureErrors,
      stop: (request) async {
        watch.stop();
        await _apply(false, request);
      },
      // A source that fails before any picture, such as a cancelled chooser, lost nothing.
      hadPicture: ({required starting}) =>
          pause.pictured || !(starting || pause.waitedForFirstPicture),
    );
    pause = SharePauseWatch(
      paused: () => desktopSources.capturePaused,
      resumed: () => desktopSources.captureResumed,
      errors: () => desktopSources.captureErrors,
      // Where the app lists nothing to choose from, the system's own chooser does.
      systemChooser: () => !desktopSources.sourcePickerUseful,
      sharesWindow: (sourceId) =>
          watch.surfaceOf(sourceId) == ShareSurface.window,
      grace: pauseGrace,
      hasSentPicture: () async {
        final sent = await readLocalShare(host.room()?.localParticipant);
        return (sent?.framesSent ?? 0) > 0;
      },
    );
  }

  final VoiceScreenShareHost host;
  final DesktopSources desktopSources;
  final VideoCodecSelector codec;
  final ScreenShareControl control;
  late final ScreenShareWatch watch;
  late final ShareSourceWatch sourceWatch;
  late final ShareSizeWatch _sizeWatch = ShareSizeWatch(
    read: () => readLocalShare(host.room()?.localParticipant),
    measure: () async {
      final stream = localShareStream(host.room()?.localParticipant);
      return stream == null ? null : measureCapturedSize(stream);
    },
    size: localShareCapturedSize,
  );
  late final SharePauseWatch pause;
  final _portalChoice = PortalShareChoice();

  /// Whether the app's window is hidden or minimized, as the host last said.
  bool windowHidden = false;

  /// Whether the running share captures the app's own main window.
  bool get sharesOwnWindow => watch.isOwnWindow(sourceWatch.request?.sourceId);

  /// Ends the running share if it captures the app's own window; true when it did.
  ///
  /// The host calls this before hiding that window, while its capture can still be stopped.
  Future<bool> endOwnWindowShare() async {
    if (!sharesOwnWindow) return false;
    watch.stop();
    await sourceWatch.end();
    return true;
  }

  final _sentNothing = StreamController<void>.broadcast();

  /// A share that ended because its encoder sent no picture; the next one uses another codec.
  Stream<void> get sentNothing => _sentNothing.stream;

  /// Ends the running share for good after its encoder sent nothing, and says so.
  ///
  /// A share that [watch] restarts by itself goes on, since the new capture uses the other codec.
  Future<void> endSilentShare(ShareRequest request) async {
    if (watch.restartsSilentShare) {
      AppLog.info(
          LogTag.voice, 'The silent window share is left to its restart');
      return;
    }
    watch.stop();
    sourceWatch.running(null);
    final outcome = await _apply(false, request);
    if (outcome != ScreenShareOutcome.stopped || _sentNothing.isClosed) return;
    _sentNothing.add(null);
  }

  /// Stops watching a share the call no longer carries, also one still starting.
  void stopWatching() {
    _turns++;
    sourceWatch.running(null);
    _stopFollowing();
  }

  /// Ends what follows a share that has a picture. [sourceWatch] keeps its request, for a stop may yet have to end the capture.
  void _stopFollowing() {
    watch.stop();
    pause.watch(null);
    _portalChoice.forget();
    _stopSizeWatch();
  }

  void _stopSizeWatch() {
    _sizeWatch.stop();
    localShareCapturedSize.value = null;
  }

  /// The share's track is gone without [setEnabled] being asked: the SFU took it or a restart lost it.
  Future<void> ended() async {
    // The unpublish of a start or restart under way belongs to the share before it.
    if (_starting == 0 && !watch.restarting) _stopFollowing();
    await control.shareEnded();
  }

  void dispose() {
    watch.stop();
    _portalChoice.forget();
    _stopSizeWatch();
    pause.dispose();
    sourceWatch.dispose();
    unawaited(_sentNothing.close());
  }

  Future<List<ScreenShareSource>> sources() async {
    final found = await host.reported(
      'list the screens and windows that can be shared',
      const <ScreenShareSource>[],
      desktopSources.list,
    );
    watch.noteSources(found);
    return found;
  }

  Future<ScreenShareOutcome> setEnabled(
      bool enabled, ShareRequest request) async {
    if (enabled && !host.mayPublish()) {
      host.noteError(const PublishNotAllowed());
      return ScreenShareOutcome.failed;
    }
    watch.stop();
    final revokes = _revokes;
    final turn = ++_turns;
    if (enabled) {
      _latestStart = turn;
      _starting++;
      _revoked = false;
      sourceWatch.starting(request);
    }
    var outcome = await _apply(enabled, request)
        .whenComplete(() => enabled ? _starting-- : null);
    if (enabled && revokes != _revokes) outcome = await _apply(false, request);
    // A stop overtook this start after its own checks; a newer start would own the share.
    if (outcome == ScreenShareOutcome.started &&
        enabled &&
        turn != _turns &&
        turn == _latestStart) {
      await _apply(false, request);
      return ScreenShareOutcome.stopped;
    }
    // A later start or stop owns the watches.
    if (turn != _turns) return outcome;
    if (await sourceWatch.started(
      enabled &&
              (outcome == ScreenShareOutcome.started ||
                  sourceWatch.failedStarting)
          ? request
          : null,
    )) {
      return ScreenShareOutcome.stopped;
    }
    if (enabled) watch.watch(request, outcome);
    return outcome;
  }

  /// How many starts are running, and how many revokes there were, so a start one overtook is undone.
  int _starting = 0;
  int _revokes = 0;

  /// Raised by every start and stop asked for, and the one of the latest start.
  int _turns = 0;
  int _latestStart = 0;

  /// A revoke was the last word on sharing; the next start clears it.
  bool _revoked = false;

  /// Speak was taken away, and sharing with it; a grant that follows starts nothing by itself.
  Future<void> revoke() async {
    _revokes++;
    _revoked = true;
    _stopFollowing();
    final request = sourceWatch.request;
    if (request != null ||
        _starting > 0 ||
        control.awaitingBroadcast ||
        isSharingScreen(host.room()?.localParticipant)) {
      await setEnabled(false, request ?? _anyShare);
    } else {
      // The SFU's unpublish can land first, and it does not end an iOS recording.
      await control.stopActiveBroadcast();
    }
  }

  /// Stops a share that landed though a revoke had ended it; any other one has its size followed.
  Future<void> onPublished() async {
    if (_revoked) {
      await setEnabled(false, _anyShare);
      return;
    }
    _sizeWatch.start();
  }

  static const _anyShare =
      ShareRequest(ScreenShareQuality.standard, null, false, null);

  Future<ScreenShareOutcome> _apply(bool enabled, ShareRequest request) async {
    final ShareRequest(:sourceId, :includeAudio, :maxHeight) = request;
    final turn = _turns;
    final quality = await _allowedQuality(enabled, request.quality);
    if (!enabled) _stopSizeWatch();
    _portalChoice.forget();
    final room = host.room();
    if (room == null) return ScreenShareOutcome.failed;
    final watching = pause.watch(enabled ? sourceId : null);
    final outcome = await control.setEnabled(
      enabled,
      quality: quality,
      sourceId: sourceId,
      includeAudio: includeAudio,
      maxHeight: maxHeight,
      publish: (enabled, options, audio) => publishScreenShare(
        room.localParticipant,
        enabled: enabled,
        options: options,
        surface: watch.surfaceOf(sourceId),
        chosen: desktopSources.sourcePickerUseful
            ? null
            : () => _portalChoice.wait(
                  abandoned: () =>
                      turn != _turns ||
                      sourceWatch.failedStarting ||
                      !identical(host.room(), room),
                ),
        includeAudio: audio,
        soundOff: () => _soundOff,
        quality: quality,
        maxHeight: maxHeight,
        measureSource: _measureAndKeep,
        codec: codec,
        endSilentShare: () => endSilentShare(request),
        sourceSilent: () => pause.sourceSilent,
      ),
      isSharing: () => isSharingScreen(room.localParticipant),
      onSettled: (error) {
        if (error != null) host.noteError(error);
        host.refresh();
      },
    );
    // The server can take the track before the start returns, which [ended] leaves to here.
    if (enabled && !isSharingScreen(room.localParticipant)) _stopSizeWatch();
    if (outcome != ScreenShareOutcome.started) pause.release(watching);
    host.refresh();
    return outcome;
  }

  Future<ScreenShareQuality> _allowedQuality(
    bool enabled,
    ScreenShareQuality chosen,
  ) async {
    if (!enabled || chosen.fps <= ScreenShareFps.fps60.value) return chosen;
    if (!await probeAnswered(codec.warm)) {
      AppLog.info(
          LogTag.voice, 'The encoder probe did not answer; sharing at 60 fps');
      return clampShareFrameRate(chosen, highFrameRateAvailable: false);
    }
    final allowed = clampShareFrameRate(
      chosen,
      highFrameRateAvailable: codec.highFrameRateAvailable,
      spaceMaxBitrateKbps: codec.spaceMaxBitrateKbps,
    );
    if (allowed != chosen) {
      AppLog.info(LogTag.voice,
          'Share ${chosen.id} is not available here; sharing ${allowed.id}');
    }
    return allowed;
  }

  Future<({int width, int height})?> _measureAndKeep(
    MediaStream stream,
  ) async {
    localShareSurface.value ??= browserShareSurface(stream);
    final size = await measureCapturedSize(stream);
    if (size != null) {
      localShareCapturedSize.value = size;
      pause.notePicture();
    }
    return size;
  }

  bool get hasAudio =>
      shareAudioPublication(host.room()?.localParticipant) != null;

  bool get audioMuted =>
      shareAudioPublication(host.room()?.localParticipant)?.muted ?? false;

  /// The person's choice for the running share, read by every start of its capture until [forgetSoundOff].
  bool _soundOff = false;

  Future<bool> setAudioMuted(bool muted) => host.reported(
        'switch the shared audio',
        false,
        () async {
          final done =
              await setShareAudioMuted(host.room()?.localParticipant, muted);
          if (done) _soundOff = muted;
          return done;
        },
      );

  /// For a share someone starts anew, which begins with its sound on.
  void forgetSoundOff() => _soundOff = false;

  Widget view(
      String identity, ValueListenable<lk.AdaptiveStreamPixelDensity> density) {
    final room = host.room();
    if (room == null) return const SizedBox.shrink();
    return ScreenShareView(room: room, identity: identity, density: density);
  }
}

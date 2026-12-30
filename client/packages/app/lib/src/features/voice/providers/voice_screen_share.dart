// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';

import 'package:slimm_rtc/rtc.dart';

import 'call_foreground_keeper.dart';
import 'voice_state.dart';
import 'voice_state_access.dart';

/// [source] corrected to what the Linux portal's chooser answered: the app asked
/// for "a screen", and a window may have been picked. Unchanged without an answer.
ScreenShareSource? sourceAsPicked(
  ScreenShareSource? source,
  ShareSurface? picked,
) => source == null || !source.isScreen || picked != ShareSurface.window
    ? source
    : ScreenShareSource(id: source.id, name: 'Window', isWindow: true);

/// Screen sharing's start/stop outcome handling and the broadcast deadline.
class VoiceScreenShare {
  VoiceScreenShare(
    this._session,
    this._foreground,
    this._access,
    this._log, {
    required this.broadcastStartTimeout,
  }) {
    _pauses = _session.screenSharePause.listen(
      (pause) => _access.state = _current.copyWith(sharePause: pause),
    );
    localShareSurface.addListener(_onPortalChoice);
  }

  void _onPortalChoice() => lastShareSource = sourceAsPicked(
    lastShareSource,
    localShareSurface.value,
  );

  late final StreamSubscription<SharePauseState> _pauses;

  final VoiceSession _session;
  final CallForegroundKeeper _foreground;
  final VoiceStateAccess _access;
  final void Function(String message, {Object? detail}) _log;

  /// How long to wait for iOS to actually start a broadcast before saying so.
  /// Long enough for the picker, its confirmation and a three second
  /// countdown; short enough that a build with no extension is not a mystery.
  final Duration broadcastStartTimeout;

  VoiceState get _current => _access.state;

  /// Whether this host can publish a screen share's own audio. True on web
  /// and Linux; see `screen_share_audio.dart` in the rtc package for why the
  /// rest cannot, or in Linux's case can only conditionally.
  bool get supportsAudio => _session.supportsScreenShareAudio;

  Timer? _broadcastDeadline;

  /// The screen the last share was started on, kept so a quality change can
  /// restart it without asking again.
  String? lastShareSourceId;

  /// What the running share captures; the screen overlay needs to know a window from a screen.
  ScreenShareSource? lastShareSource;

  /// Whether a share can be stopped and started again with no picker or
  /// permission prompt: only where this app lists the sources itself and the
  /// choice is its own (Windows, macOS), never Wayland, web or mobile.
  bool get screenShareRestartable =>
      _session.screenShareNeedsSource && _session.screenShareSourcePickerUseful;

  /// Counts what was asked of the share, a revoke included, so a restart between
  /// its two steps, or a start still waiting for consent, sees a later ask.
  int get asks => _asks;
  int _asks = 0;

  /// Counts the shares someone chose to start; a [setScreenShare] that only restarts the running one is the same share.
  int get shares => _shares;
  int _shares = 0;

  /// The latest [setScreenShare]; an earlier one that returns late writes nothing.
  int _latestCall = 0;

  /// Speak was taken away; nothing under way starts a share, even if it is given back.
  void noteSpeakLost() => _asks++;

  Future<void> setScreenShare(
    bool enabled, {
    ScreenShareQuality quality = ScreenShareQuality.standard,
    String? sourceId,
    bool includeAudio = false,
    int? maxHeight,
    ScreenShareSource? source,
    bool restart = false,
    bool keepSound = false,
  }) async {
    final ask = _latestCall = ++_asks;
    if (enabled && !restart) {
      _shares++;
      if (!keepSound) _session.forgetShareSoundOff();
    }
    cancelBroadcastDeadline();
    if (enabled) dismissNothingShared();
    if (enabled && sourceId != null) lastShareSourceId = sourceId;
    lastShareSource = enabled ? source : null;
    final clearance = enabled
        ? await _foreground.beforeShare()
        : ShareClearance.ready;
    if (clearance != ShareClearance.ready) {
      // An ask that came meanwhile settles the share itself.
      if (ask != _latestCall) return;
      _foreground.shareSettled(started: false);
      _access.state = _current.copyWith(
        screenSharing: false,
        error: clearance == ShareClearance.refused
            ? 'Screen sharing needs permission to capture the screen.'
            : 'Android did not start screen sharing. Try again.',
        retryable: true,
      );
      return;
    }
    if (ask != _asks) return _foreground.shareSettled(started: false);
    final outcome = await _session.setScreenShareEnabled(
      enabled,
      quality: quality,
      sourceId: sourceId,
      // Defended here too, not only in the UI: a settings value can outlive a platform switch.
      includeAudio: includeAudio && supportsAudio,
      maxHeight: maxHeight,
    );
    // Not [_asks]: a lost speak grant raises that too, and this call must still settle.
    if (ask != _latestCall) return;
    _foreground.shareSettled(started: outcome == ScreenShareOutcome.started);
    switch (outcome) {
      case ScreenShareOutcome.started:
        _access.state = _current.copyWith(
          screenSharing: true,
          shareAudio: shareAudioNow(),
          clearError: shareAudioNote.value == null,
          error: shareAudioNote.value,
          retryable: false,
        );
      case ScreenShareOutcome.stopped:
        _access.state = _current.copyWith(
          screenSharing: false,
          awaitingBroadcast: false,
          shareAudio: ShareAudio.none,
          // A start that ended at once has already said why.
          clearError: !enabled,
        );
      case ScreenShareOutcome.pendingBroadcast:
        _access.state = _current.copyWith(
          awaitingBroadcast: true,
          clearError: true,
        );
        _broadcastDeadline = Timer(
          broadcastStartTimeout,
          _reportBroadcastNeverStarted,
        );
      case ScreenShareOutcome.unsupported:
        _access.state = _current.copyWith(
          screenSharing: false,
          awaitingBroadcast: false,
          error:
              'This build cannot share a screen: its screen recording '
              'extension is missing or not set up.',
          retryable: false,
        );
      case ScreenShareOutcome.failed:
        _reportFailed(enabled);
    }
  }

  void _reportFailed(bool enabled) {
    final cause = _session.lastError;
    _log(
      'Could not ${enabled ? 'start' : 'stop'} the screen share',
      detail: cause,
    );
    final why = enabled ? _startFailure(cause) : 'Could not stop sharing.';
    _access.state = _current.copyWith(
      screenSharing: false,
      awaitingBroadcast: false,
      // Closing the browser's own chooser is a change of mind, not an error.
      clearError: why == null,
      error: why,
    );
  }

  /// The plain sentence for a share that did not start; the cause is in the log.
  String? _startFailure(Object? cause) =>
      switch (classifyScreenShareFailure(cause)) {
        ScreenShareFailureReason.cancelled => null,
        ScreenShareFailureReason.blockedBySystem =>
          'Could not start sharing. Your computer does not allow screen '
              'capture here. Check its privacy settings.',
        ScreenShareFailureReason.unreadable =>
          'Could not start sharing. That screen or window could not be '
              'captured. Try another one.',
        ScreenShareFailureReason.unknown =>
          'Could not start sharing. The capture was refused.',
      };

  /// The capture failed and the session ended the share. With no picture ever
  /// [shown], a cancelled chooser and a failed start cannot be told apart, and
  /// neither is an error.
  void reportShareSourceLost({required bool shown}) {
    _log('The share source is gone; sharing stopped (shown: $shown)');
    if (shown) {
      _shareEnded(_lostWhy);
      return;
    }
    _access.state = _current.copyWith(
      screenSharing: false,
      shareAudio: ShareAudio.none,
      nothingWasShared: true,
    );
  }

  /// The portal ends a closed window and a stop from the desktop's own indicator alike.
  String get _lostWhy {
    if (lastShareSource?.isScreen ?? false) {
      return 'Sharing was stopped outside slim-m.';
    }
    return _session.screenShareSourcePickerUseful
        ? 'The window you were sharing closed, so sharing stopped.'
        : 'Sharing stopped: the window closed, or it was stopped outside slim-m.';
  }

  void dismissNothingShared() {
    if (!_current.nothingWasShared) return;
    _access.state = _current.copyWith(nothingWasShared: false);
  }

  /// The encoder sent no picture and the session ended the share; the next one uses another codec.
  void reportShareSentNothing() {
    _log('The screen share sent no picture; sharing stopped');
    _shareEnded('Your screen share sent no picture. Start it again.');
  }

  void _shareEnded(String why) => _access.state = _current.copyWith(
    screenSharing: false,
    shareAudio: ShareAudio.none,
    error: why,
  );

  /// Tells the share watch whether the app's window is hidden or minimized.
  void noteWindowHidden(bool hidden) => _session.windowHidden = hidden;

  /// Ends a share of the app's own window before that window is hidden, and says why.
  Future<bool> endOwnWindowShare() async {
    final ended = await _session.endOwnWindowShare();
    if (!ended) return false;
    _log(
      'Sharing the slim-m window stopped because the window is being hidden',
    );
    _shareEnded(
      'Sharing stopped because slim-m was hidden. Share a screen to keep sharing while it is in the tray.',
    );
    return true;
  }

  ShareAudio shareAudioNow() {
    if (!_session.screenShareHasAudio) return ShareAudio.none;
    return _session.screenShareAudioMuted ? ShareAudio.muted : ShareAudio.on;
  }

  /// Silences or restores the running share's audio without ending the share.
  Future<void> setScreenShareAudioOn(bool on) async {
    if (_current.shareAudio == ShareAudio.none) return;
    final done = await _session.setScreenShareAudioMuted(!on);
    if (!done) {
      _log('Could not switch the shared audio', detail: _session.lastError);
      return;
    }
    _access.state = _current.copyWith(
      shareAudio: on ? ShareAudio.on : ShareAudio.muted,
    );
  }

  /// The user was shown a broadcast picker and nothing came of it: they
  /// dismissed it, or there was nothing in it to pick. Either way the share
  /// is not happening, and saying nothing would leave the button pretending.
  void _reportBroadcastNeverStarted() {
    _broadcastDeadline = null;
    if (!_current.awaitingBroadcast) return;
    _access.state = _current.copyWith(
      awaitingBroadcast: false,
      screenSharing: false,
      error:
          'Screen sharing never started. Tap share again and choose Start '
          'Broadcast. If nothing appeared to choose, this build has no screen '
          'recording extension.',
    );
  }

  void dispose() {
    cancelBroadcastDeadline();
    localShareSurface.removeListener(_onPortalChoice);
    unawaited(_pauses.cancel());
  }

  void cancelBroadcastDeadline() {
    _broadcastDeadline?.cancel();
    _broadcastDeadline = null;
  }
}

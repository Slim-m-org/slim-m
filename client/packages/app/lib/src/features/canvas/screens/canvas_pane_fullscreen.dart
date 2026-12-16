// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'canvas_pane.dart';

/// Entering and leaving fullscreen, and the tool swap that rides with it.
///
/// A `part of` rather than plain methods for the same reason
/// `_CanvasPaneHelpers` and `_CanvasPaneGestures` already are:
/// `canvas_pane.dart` has no room under the file budget, and this needs
/// `_CanvasPaneState`'s own fields. `setState` and `mounted` are `@protected`
/// on `State`, so nothing here calls either directly - `_refresh` is the
/// bridge that already exists for exactly that.
extension _CanvasPaneFullscreen on _CanvasPaneState {
  bool get _fullscreen =>
      ref.watch(canvasFullscreenProvider) == widget.channelId;

  /// Flips fullscreen for this channel, disarming the pen on the way in and
  /// putting the previous tool back on the way out.
  ///
  /// The tool swap is what makes a viewing mode safe to offer at all: with
  /// the tool strip folded away, a one-finger drag would otherwise still draw
  /// with whatever was armed, because `CanvasSurface` pans and zooms on two
  /// pointers only. [CanvasTool.pan] places nothing, and on empty space it
  /// selects nothing either, so a drag through open canvas does what a person
  /// entering a "just show me the content" mode expects it to.
  void _toggleFullscreen() {
    final notifier = ref.read(canvasFullscreenProvider.notifier);
    if (_fullscreen) {
      if (_focusedTileKey != null) _announce('Exited full screen');
      notifier.state = null;
      ref.read(canvasFocusedTileProvider.notifier).state = null;
      _holds.release();
      ref.read(canvasFullscreenFromFocusProvider.notifier).state = null;
      ref.read(canvasFocusFromFollowProvider.notifier).state = null;
      // A tool picked while fullscreen stays; the pan the entry set gives way to whatever was armed before, or the default if this pane opened straight into fullscreen.
      _refresh(() {
        final before = _toolBeforeFullscreen;
        if (_tool == CanvasTool.pan && before != null) _tool = before;
      });
      _toolBeforeFullscreen = null;
      return;
    }
    notifier.state = widget.channelId;
    _refresh(() {
      _toolBeforeFullscreen = _tool;
      _tool = CanvasTool.pan;
    });
  }

  /// Steps out of a focused tile first when fullscreen was entered by hand, and leaves fullscreen otherwise.
  void _escapeFullscreen() {
    if (_fullscreen &&
        _focusedTileKey != null &&
        ref.read(canvasFullscreenFromFocusProvider) != widget.channelId) {
      _focusTile(null);
      return;
    }
    _toggleFullscreen();
  }

  String? get _focusedTileKey {
    final focus = ref.watch(canvasFocusedTileProvider);
    return focus?.channelId == widget.channelId ? focus!.tileKey : null;
  }

  /// Fills the pane with one call tile's feed under the ink, going fullscreen to give it room; null puts both back.
  ///
  /// Opening a tile starts its stream, but being taken there by [following] somebody does not.
  void _focusTile(String? tileKey, {bool following = false}) {
    // The feed reports a lost share after the frame, by which time this pane may be gone.
    if (!_mounted) return;
    final focus = ref.read(canvasFocusedTileProvider.notifier);
    if (tileKey != null) {
      if (!following) {
        watchStream(
          ref,
          presenceTileIdentity(tileKey),
          screenShare: presenceTileKind(tileKey) == screenTrackKind,
        );
      }
      if (focus.state?.tileKey != tileKey) _announceTile(tileKey);
      focus.state = (channelId: widget.channelId, tileKey: tileKey);
      _holds.enter();
      if (ref.read(canvasFullscreenProvider) != widget.channelId) {
        ref.read(canvasFullscreenFromFocusProvider.notifier).state =
            widget.channelId;
        _toggleFullscreen();
      }
      return;
    }
    if (focus.state?.channelId != widget.channelId) return;
    ref.read(canvasFocusFromFollowProvider.notifier).state = null;
    _holds.release();
    if (ref.read(canvasFullscreenFromFocusProvider) == widget.channelId) {
      _toggleFullscreen();
      return;
    }
    _announce('Exited full screen');
    focus.state = null;
  }

  /// Follows the followed person into and out of full screen on the same tile (decision 0081).
  void _onFollowedTile() {
    final relay = _engine.viewRelay;
    final tile = relay.followedTile.value;
    if (tile != null) {
      if (!_tileIsLive(tile)) return;
      ref.read(canvasFocusFromFollowProvider.notifier).state = widget.channelId;
      _focusTile(tile, following: true);
      return;
    }
    // Ending the follow leaves the viewer where they are; only the followed person leaving full screen takes them out.
    if (relay.following.value == null) {
      ref.read(canvasFocusFromFollowProvider.notifier).state = null;
    } else if (ref.read(canvasFocusFromFollowProvider) == widget.channelId) {
      unawaited(_leaveWithFollowed(relay.following.value!));
    }
  }

  // Putting the old camera back would otherwise read as the viewer panning away and end the follow.
  Future<void> _leaveWithFollowed(String followed) async {
    await leaveFullscreenThenSettle(() => _focusTile(null));
    final relay = _engine.viewRelay;
    if (_mounted && relay.following.value == null) relay.follow(followed);
  }

  VoiceParticipant? _participantOf(String tileKey) => ref
      .read(voiceControllerProvider)
      .participants
      .where((p) => p.identity == presenceTileIdentity(tileKey))
      .firstOrNull;

  bool _tileIsLive(String tileKey) {
    final participant = _participantOf(tileKey);
    if (participant == null) return false;
    return presenceTileKind(tileKey) == screenTrackKind
        ? participant.isScreenSharing
        : participant.isCameraOn;
  }

  void _announceTile(String tileKey) {
    final participant = _participantOf(tileKey);
    if (participant == null) return;
    final isScreen = presenceTileKind(tileKey) == screenTrackKind;
    final label = isScreen
        ? presenceScreenLabel(participant)
        : (participant.isLocal ? 'Your camera' : participant.name);
    _announce('Full screen, $label');
  }

  void _announce(String text) {
    final view = View.maybeOf(context);
    if (view == null) return;
    final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
    unawaited(SemanticsService.sendAnnouncement(view, text, direction));
  }

  /// A pane that mounts while its channel is still fullscreen (the provider
  /// outlives it) gets the same disarmed pen [_toggleFullscreen] gives one
  /// that entered it, and the same tool to restore on the way out.
  void _disarmIfAlreadyFullscreen() {
    if (ref.read(canvasFocusedTileProvider)?.channelId == widget.channelId) {
      // enter writes provider state, which a build phase must not.
      scheduleMicrotask(() {
        // The feed may have ended and cleared the focus before this ran.
        final focusedStill =
            ref.read(canvasFocusedTileProvider)?.channelId == widget.channelId;
        if (!_mounted || !focusedStill) return;
        _holds.enter();
      });
    }
    if (ref.read(canvasFullscreenProvider) != widget.channelId) return;
    _toolBeforeFullscreen = _tool;
    _tool = CanvasTool.pan;
  }

  /// Closes the canvas outright. Clears fullscreen in the same motion, or a
  /// channel reopened later would come back with its chrome already dropped
  /// and no memory of why.
  void _closeCanvas() {
    _holds.release();
    ref.read(canvasFullscreenFromFocusProvider.notifier).state = null;
    ref.read(canvasFocusFromFollowProvider.notifier).state = null;
    ref.read(canvasFocusedTileProvider.notifier).state = null;
    ref.read(canvasFullscreenProvider.notifier).state = null;
    ref.read(canvasOpenProvider.notifier).state = null;
  }

  /// Hanging up closes the canvas with the call. The owner hung up from the
  /// fullscreen canvas and was left on an empty grid with one button; closing
  /// it by hand minutes later remounted `VoiceScreen` past
  /// `VoiceState.rejoinGuardWindow`, which read as a fresh arrival and joined
  /// the call straight back. Closing here, in the same motion as the leave,
  /// lands inside that window, so the voice screen shows the recap instead.
  /// Only the call *ending* counts - a canvas opened outside any call never
  /// sees this transition and stays put.
  void _closeWhenCallEnds(VoiceFlags? previous, VoiceFlags next) {
    if (previous?.channelId != widget.channelId) return;
    if (next.channelId != null) return;
    if (ref.read(canvasOpenProvider) != widget.channelId) return;
    _closeCanvas();
  }
}

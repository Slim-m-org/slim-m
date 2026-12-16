// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which people's screen shares, or cameras, the viewer is not watching.
///
/// A hide is remembered per person and beats the automatic switch. A watch
/// clears a hide and lasts for the rest of this call only, so the next call
/// starts from the switch again.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_rtc/rtc.dart';

import 'share_choices.dart';

/// People whose stream is unwatched, and the one share given the room.
class ShareWatchState {
  const ShareWatchState({
    this.stopped = const {},
    this.focused,
    this.held = const {},
  });

  final Set<String> stopped;
  final String? focused;

  /// Sharers kept unwatched by something other than the viewer's own choice,
  /// such as a direct-play player standing in for the share. A held sharer
  /// stays in [stopped] even while they are not sharing, so the share cannot
  /// be subscribed in the gap before it is stopped again.
  final Set<String> held;

  /// Whether [identity]'s stream shows as a "watch" box, as opposed to a held one a player stands in for.
  bool unwatched(String identity) =>
      stopped.contains(identity) && !held.contains(identity);
}

/// The video-subscription keys for the [stopped] people's streams.
Set<String> blockedStreamKeys(
  Set<String> stopped, {
  required bool screenShare,
}) => {
  for (final id in stopped)
    videoSubscriptionKey(identity: id, screenShare: screenShare),
};

/// One kind of stream, screen shares or cameras, and who the viewer is not watching.
class StreamWatchController extends StateNotifier<ShareWatchState> {
  StreamWatchController(
    this._applyBlocked, {
    required this.screenShare,
    HiddenStreamStore? store,
    bool Function()? autoWatch,
  }) : _store = store,
       _autoWatch = autoWatch ?? (() => true),
       super(const ShareWatchState()) {
    _load();
  }

  final bool screenShare;
  final void Function(Set<String> keys) _applyBlocked;
  final HiddenStreamStore? _store;
  final bool Function() _autoWatch;

  /// Remembered hides, oldest first.
  final List<String> _hidden = [];

  /// Watched on purpose during this call, which survives the person stopping and starting again.
  final Set<String> _watching = {};

  /// Own previews hidden for this call; never remembered.
  final Set<String> _previewHidden = {};
  final Set<String> _autoStopped = {};
  Set<String> _streaming = {};
  Set<String> _self = {};
  Set<String>? _applied;
  bool _loaded = false;

  /// Reads remembered hides once the store can; a provider can be built before preferences load.
  void _load() {
    if (_loaded) return;
    final stored = _store?.load();
    if (stored == null) return;
    _loaded = true;
    _hidden.insertAll(
      0,
      stored.where((id) => !_watching.contains(id) && !_hidden.contains(id)),
    );
    state = _derive(focused: state.focused);
  }

  ShareWatchState _derive({required String? focused, Set<String>? held}) {
    final keptHeld = held ?? state.held;
    final stopped = {
      // A hide is per device, so another account's hide of this person must not grey their own preview.
      ..._hidden.where((id) => !_self.contains(id)),
      ..._previewHidden,
      ..._autoStopped,
      ...keptHeld,
    };
    return ShareWatchState(
      stopped: stopped,
      focused: stopped.contains(focused) ? null : focused,
      held: keptHeld,
    );
  }

  /// [apply] false leaves the session's block list as it is until the next publish sends it whole.
  void _publish({
    required String? focused,
    Set<String>? held,
    bool apply = true,
  }) {
    final next = _derive(focused: focused, held: held);
    final changed =
        next.focused != state.focused ||
        next.stopped.length != state.stopped.length ||
        !next.stopped.containsAll(state.stopped) ||
        next.held.length != state.held.length ||
        !next.held.containsAll(state.held);
    if (changed) state = next;
    if (!apply) {
      _applied = null;
      return;
    }
    if (_applied == null ||
        _applied!.length != next.stopped.length ||
        !_applied!.containsAll(next.stopped)) {
      _applied = {...next.stopped};
      _applyBlocked(blockedStreamKeys(next.stopped, screenShare: screenShare));
    }
  }

  void _remember(String identity) {
    _hidden
      ..remove(identity)
      ..add(identity);
    while (_hidden.length > kMaxShareChoices) {
      _hidden.removeAt(0);
    }
    _store?.save(List.of(_hidden));
  }

  /// Hides [identity]'s stream; remembered, except for the viewer's own preview.
  void stop(String identity) {
    _load();
    _watching.remove(identity);
    _autoStopped.remove(identity);
    if (_self.contains(identity)) {
      _previewHidden.add(identity);
    } else {
      _remember(identity);
    }
    _publish(focused: state.focused);
  }

  /// Watches [identity]'s stream for the rest of this call, forgetting a remembered hide.
  void watch(String identity) {
    _load();
    if (!state.stopped.contains(identity)) return;
    _watching.add(identity);
    _autoStopped.remove(identity);
    _previewHidden.remove(identity);
    if (_hidden.remove(identity)) _store?.save(List.of(_hidden));
    _publish(focused: state.focused, held: {...state.held}..remove(identity));
  }

  /// Gives a held share back for a player that stood in for it: whoever watched that player watches the share, unless they hid it.
  void release(String identity) {
    if (!state.held.contains(identity)) return;
    if (!_hidden.contains(identity)) {
      _watching.add(identity);
      _autoStopped.remove(identity);
    }
    _publish(focused: state.focused, held: {...state.held}..remove(identity));
  }

  /// Keeps [identity]'s stream unwatched until [release] or [watch] gives it back.
  void hold(String identity) =>
      _publish(focused: state.focused, held: {...state.held, identity});

  /// Forgets this call's watches and offers; remembered hides stay.
  ///
  /// On a [switching] of channels the old room outlives this by a moment, so its block list stays until the next roster replaces it.
  void clear({bool switching = false}) {
    _streaming = {};
    _self = {};
    _autoStopped.clear();
    _watching.clear();
    _previewHidden.clear();
    _publish(focused: null, held: const {}, apply: !switching);
  }

  /// The automatic switch went on: everyone not hidden is watched from now.
  void autoWatchTurnedOn() {
    _autoStopped.clear();
    _publish(focused: state.focused);
  }

  /// A null [identity] returns to the grid.
  void focus(String? identity) => state = ShareWatchState(
    stopped: state.stopped,
    focused: identity,
    held: state.held,
  );

  /// Offers each new stream, unwatched when the switch is off, and forgets nobody.
  ///
  /// Safe on a roster that may be half of a dropped call, so a stream is blocked before any frame or the end of a join.
  void offer(Set<String> streaming, {Set<String> self = const {}}) {
    _load();
    // An empty roster is a dropped or switched call, which says nothing about who streams.
    if (streaming.isEmpty && self.isEmpty) return;
    final fresh = streaming.difference(_streaming).difference(self);
    _streaming = {..._streaming, ...streaming};
    _self = {..._self, ...self};
    if (!_autoWatch()) {
      _autoStopped.addAll(
        fresh.where((id) => !_hidden.contains(id) && !_watching.contains(id)),
      );
    }
    fresh.forEach(_logUnwatched);
    _publish(focused: state.focused);
  }

  /// [offer], then ends the offers and the focus of people who stopped.
  void prune(Set<String> streaming, {Set<String> self = const {}}) {
    offer(streaming, self: self);
    _streaming = {...streaming};
    _self = {...self};
    _autoStopped.removeWhere((id) => !streaming.contains(id));
    final focused = streaming.contains(state.focused) ? state.focused : null;
    _publish(focused: focused);
  }

  /// Says in the debug log why a new stream is not being received.
  void _logUnwatched(String identity) {
    final why = _hidden.contains(identity)
        ? 'the viewer hid this person'
        : _autoStopped.contains(identity)
        ? 'automatic watching is off'
        : null;
    if (why == null) return;
    final kind = screenShare ? 'Screen share' : 'Camera';
    // The log is a provider too, and this can run while the watch provider is being built.
    scheduleMicrotask(
      () => AppLog.info(LogTag.voice, '$kind of $identity not received: $why'),
    );
  }
}

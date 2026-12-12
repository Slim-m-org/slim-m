// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which screen shares the viewer watches, and which one has their focus.
///
/// A share is keyed by its sharer. A viewer's explicit watch or stop is
/// remembered per person across shares and calls; without one, the
/// "watch shares automatically" setting decides whether a new share starts watched.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/providers.dart';
import '../../messages/providers/attachment_preview_bytes.dart'
    show attachmentPreviewScope;
import 'share_choices.dart';
import 'voice_controller.dart';
import 'voice_settings_controller.dart';
import 'voice_flags.dart';

/// Sharers the viewer stopped watching, and the one share given the room.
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
}

/// Every watched sharer: the focused one first, then remote in roster order, then local.
List<VoiceParticipant> activeShares(
  List<VoiceParticipant> participants, {
  Set<String> stopped = const {},
  String? focusedIdentity,
}) {
  final remote = <VoiceParticipant>[];
  final local = <VoiceParticipant>[];
  for (final p in participants) {
    if (!p.isScreenSharing || stopped.contains(p.identity)) continue;
    (p.isLocal ? local : remote).add(p);
  }
  final all = [...remote, ...local];
  final focusAt = all.indexWhere((p) => p.identity == focusedIdentity);
  if (focusAt > 0) all.insert(0, all.removeAt(focusAt));
  return all;
}

/// The video-subscription keys for [stopped] shares.
Set<String> blockedShareKeys(Set<String> stopped) => {
  for (final id in stopped)
    videoSubscriptionKey(identity: id, screenShare: true),
};

class ShareWatchController extends StateNotifier<ShareWatchState> {
  ShareWatchController(
    this._applyBlocked, {
    ShareChoiceStore? store,
    bool Function()? autoWatch,
  }) : _store = store,
       _autoWatch = autoWatch ?? (() => true),
       super(const ShareWatchState()) {
    _load();
  }

  bool _loaded = false;

  /// Reads remembered choices once the store can; a provider can be built before preferences load.
  void _load() {
    if (_loaded) return;
    final stored = _store == null ? const <String, bool>{} : _store.load();
    if (stored == null) return;
    _loaded = true;
    _choices.addAll({...stored, ..._choices});
    state = _derive(focused: state.focused);
  }

  final void Function(Set<String> keys) _applyBlocked;
  final ShareChoiceStore? _store;
  final bool Function() _autoWatch;
  final Map<String, bool> _choices = {};
  final Set<String> _autoStopped = {};
  Set<String> _sharing = {};
  Set<String>? _applied;

  /// Remembered stops, new shares kept unwatched by the auto-watch setting, and holds.
  ShareWatchState _derive({required String? focused, Set<String>? held}) {
    final keptHeld = held ?? state.held;
    final stopped = {
      for (final e in _choices.entries)
        if (!e.value) e.key,
      ..._autoStopped,
      ...keptHeld,
    };
    final keptFocus = stopped.contains(focused) ? null : focused;
    return ShareWatchState(
      stopped: stopped,
      focused: keptFocus,
      held: keptHeld,
    );
  }

  void _publish({required String? focused, Set<String>? held}) {
    final next = _derive(focused: focused, held: held);
    final changed =
        next.focused != state.focused ||
        next.stopped.length != state.stopped.length ||
        !next.stopped.containsAll(state.stopped) ||
        next.held.length != state.held.length ||
        !next.held.containsAll(state.held);
    if (changed) state = next;
    if (_applied == null ||
        _applied!.length != next.stopped.length ||
        !_applied!.containsAll(next.stopped)) {
      _applied = {...next.stopped};
      _applyBlocked(blockedShareKeys(next.stopped));
    }
  }

  void _remember(String identity, {required bool watching}) {
    _choices
      ..remove(identity)
      ..[identity] = watching;
    while (_choices.length > kMaxShareChoices) {
      _choices.remove(_choices.keys.first);
    }
    _store?.save(_choices);
  }

  void stop(String identity) {
    _load();
    _autoStopped.remove(identity);
    _remember(identity, watching: false);
    _publish(focused: state.focused);
  }

  void watch(String identity) {
    _load();
    if (!state.stopped.contains(identity)) return;
    _autoStopped.remove(identity);
    _remember(identity, watching: true);
    _publish(focused: state.focused, held: {...state.held}..remove(identity));
  }

  /// Gives a held share back without recording a choice, for a player that stood in for it.
  void release(String identity) {
    if (!state.held.contains(identity)) return;
    _publish(focused: state.focused, held: {...state.held}..remove(identity));
  }

  /// Keeps [identity]'s share unwatched until [release] or [watch] gives it back.
  void hold(String identity) =>
      _publish(focused: state.focused, held: {...state.held, identity});

  /// Forgets the call's own state; remembered choices stay.
  void clear() {
    _sharing = {};
    _autoStopped.clear();
    _publish(focused: null, held: const {});
  }

  /// A null [identity] returns to the grid.
  void focus(String? identity) => state = ShareWatchState(
    stopped: state.stopped,
    focused: identity,
    held: state.held,
  );

  /// Learns who is sharing: ends focus on people who stopped, and offers each new share unwatched when auto-watch is off.
  void prune(Set<String> sharing, {Set<String> self = const {}}) {
    _load();
    final fresh = sharing.difference(_sharing).difference(self);
    _sharing = {...sharing};
    if (!_autoWatch()) {
      _autoStopped.addAll(fresh.where((id) => !_choices.containsKey(id)));
    }
    _autoStopped.removeWhere((id) => !sharing.contains(id));
    final focused = sharing.contains(state.focused) ? state.focused : null;
    _publish(focused: focused);
  }
}

final shareWatchProvider =
    StateNotifierProvider<ShareWatchController, ShareWatchState>((ref) {
      final controller = ShareWatchController(
        (keys) => ref
            .read(voiceControllerProvider.notifier)
            .cameras
            .setVideoBlocked(keys),
        store: PrefsShareChoiceStore(
          () => ref.read(preferencesProvider).valueOrNull,
          attachmentPreviewScope(ref.watch(serverUrlProvider)),
        ),
        autoWatch: () => ref.read(
          voiceSettingsControllerProvider.select((s) => s.autoWatchShares),
        ),
      );
      // A dropped call reports an empty roster, then its state; a frame shows both together, so the choices wait for the rejoin.
      ref.listen<List<VoiceParticipant>>(voiceParticipantsProvider, (
        _,
        participants,
      ) {
        if (ref.read(voiceFlagsProvider).state != VoiceSessionState.connected) {
          return;
        }
        controller.prune(
          {
            for (final p in participants)
              if (p.isScreenSharing) p.identity,
          },
          self: {
            for (final p in participants)
              if (p.isLocal) p.identity,
          },
        );
      }, fireImmediately: true);
      // At once: a call that ends in a hidden window must not hand its choices to the next one.
      ref.listen<String?>(voiceChannelAtOnce, (_, _) => controller.clear());
      return controller;
    });

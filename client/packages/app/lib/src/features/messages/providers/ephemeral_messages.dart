// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's private answers, held in memory until dismissed or lapsed, three
/// per channel at most.
///
/// Nothing here is stored or fetched: the server never keeps one and offers no
/// way to read it back, so a reload loses them by design. See
/// docs/decisions/0037-ephemeral-bot-messages.md.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/live_events.dart';
import '../../../providers/session_scope.dart';

/// The most private answers one channel keeps; a new one drops the oldest.
const maxEphemeralPerChannel = 3;

/// How long a private answer stays before it goes on its own: as long as the
/// server takes a press on its buttons (`INTERACTION_WINDOW_MS`).
const ephemeralLifetime = Duration(minutes: 15);

class EphemeralMessagesController
    extends StateNotifier<Map<String, List<api.EphemeralMessage>>> {
  EphemeralMessagesController(this._ref) : super(const {}) {
    _sub = _ref.read(liveEventsProvider).listen((event) {
      if (event case api.MessageEphemeral(:final message)) add(message);
    });
  }

  final Ref _ref;
  late final StreamSubscription<api.ServerEvent> _sub;

  /// Counted from arrival, never from the server clock, and on whether or not
  /// the row is on screen.
  final Map<String, Timer> _lapses = {};

  /// A redelivered id is an edit: it replaces itself, and the server renews
  /// its buttons, so its time starts over too.
  void add(api.EphemeralMessage message) {
    final current = state[message.channelId] ?? const [];
    final kept = [
      for (final m in current)
        if (m.id != message.id) m,
      message,
    ];
    while (kept.length > maxEphemeralPerChannel) {
      _lapses.remove(kept.removeAt(0).id)?.cancel();
    }
    _lapses[message.id]?.cancel();
    _lapses[message.id] = Timer(
      ephemeralLifetime,
      () => dismiss(message.channelId, message.id),
    );
    state = {...state, message.channelId: kept};
  }

  void dismiss(String channelId, String id) {
    final current = state[channelId];
    if (current == null || !mounted) return;
    _lapses.remove(id)?.cancel();
    final kept = [
      for (final m in current)
        if (m.id != id) m,
    ];
    state = {...state, channelId: kept};
  }

  @override
  void dispose() {
    for (final lapse in _lapses.values) {
      lapse.cancel();
    }
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// Not `autoDispose`: a private answer must survive leaving the channel and
/// coming back. Reset when the session ends.
final ephemeralMessagesProvider =
    StateNotifierProvider<
      EphemeralMessagesController,
      Map<String, List<api.EphemeralMessage>>
    >((ref) {
      followSession(ref);
      return EphemeralMessagesController(ref);
    });

/// One channel's private answers, oldest first.
final channelEphemeralMessagesProvider =
    Provider.family<List<api.EphemeralMessage>, String>(
      (ref, channelId) => ref.watch(
        ephemeralMessagesProvider.select(
          (all) => all[channelId] ?? const <api.EphemeralMessage>[],
        ),
      ),
    );

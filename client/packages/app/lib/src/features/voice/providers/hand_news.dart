// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who raised a hand just now, for the quiet line in the call and for screen readers. It never makes a sound.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/session_scope.dart';
import 'call_arrivals.dart' show CallPerson, kArrivalSettle, kArrivalShown;
import 'voice_controller.dart';

/// [serial] moves only when somebody's hand went up.
class HandNews {
  const HandNews({this.people = const [], this.serial = 0});

  final List<CallPerson> people;
  final int serial;

  @override
  bool operator ==(Object other) =>
      other is HandNews &&
      other.serial == serial &&
      listEquals(other.people, people);

  @override
  int get hashCode => Object.hash(serial, Object.hashAll(people));
}

class _Hands {
  _Hands(this.channelId, this.live, this.up);

  factory _Hands.of(VoiceState s) => _Hands(
    s.channelId,
    s.state == VoiceSessionState.connected && !s.rejoining && !s.reconnecting,
    {
      for (final p in s.participants)
        if (!p.isLocal && p.handRaised)
          (id: p.identity, name: p.name): p.handRaisedAt!,
    },
  );

  final String? channelId;
  final bool live;
  final Map<CallPerson, int> up;

  @override
  bool operator ==(Object other) =>
      other is _Hands &&
      other.channelId == channelId &&
      other.live == live &&
      mapEquals(other.up, up);

  @override
  int get hashCode =>
      Object.hash(channelId, live, Object.hashAllUnordered(up.values));
}

final handNewsProvider = NotifierProvider<HandNewsNotifier, HandNews>(
  HandNewsNotifier.new,
);

class HandNewsNotifier extends Notifier<HandNews> {
  String? _channelId;
  DateTime _entered = clock.now();

  /// Every hand already told of, by when it went up, so one that comes back with its owner's connection is not news.
  final _told = <(String, int)>{};
  Timer? _shown;

  @override
  HandNews build() {
    followSession(ref);
    ref.onDispose(() => _shown?.cancel());
    final now = _Hands.of(ref.read(voiceControllerProvider));
    _enter(now.channelId);
    _news(now);
    ref.listen(
      voiceControllerProvider.select(_Hands.of),
      (_, next) => _observe(next),
    );
    return const HandNews();
  }

  void _observe(_Hands now) {
    if (now.channelId != _channelId) {
      _enter(now.channelId);
      if (state.people.isNotEmpty) _show(const []);
    }
    if (!now.live) return;
    final raised = _news(now);
    final still = [
      for (final person in state.people)
        if (now.up.containsKey(person)) person,
    ];
    final settled = clock.now().difference(_entered) >= kArrivalSettle;
    if (raised.isNotEmpty && settled) {
      _shown?.cancel();
      _shown = Timer(kArrivalShown, () => _show(const []));
      state = HandNews(
        people: [
          for (final person in still)
            if (!raised.contains(person)) person,
          ...raised,
        ],
        serial: state.serial + 1,
      );
    } else if (still.length != state.people.length) {
      _show(still);
    }
  }

  /// Hands that were up before this device came are in the list, not in the news.
  void _enter(String? channelId) {
    _channelId = channelId;
    _entered = clock.now();
    _told.clear();
    _shown?.cancel();
  }

  List<CallPerson> _news(_Hands now) => [
    for (final MapEntry(key: person, value: at) in now.up.entries)
      if (_told.add((person.id, at))) person,
  ];

  void _show(List<CallPerson> people) =>
      state = HandNews(people: people, serial: state.serial);
}

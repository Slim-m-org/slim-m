// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who joined or left the call just now, for a full screen view that hides it.
///
/// Watched only while such a view is up, so opening one starts from the people already there.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../settings/providers/flap_gate.dart';
import '../../settings/providers/notification_sound_rules.dart';
import 'voice_controller.dart';

/// How long a notice stays up.
const kArrivalShown = Duration(seconds: 4);

/// How long someone may be gone before it counts as leaving, so a dropped connection that returns says nothing.
const kArrivalLeaveGrace = Duration(seconds: 6);

/// After this device connects or reconnects, how long the roster is only read, never announced.
const kArrivalSettle = Duration(seconds: 5);

/// How long someone who was there before this device dropped may take to come back without being announced.
const kArrivalRemember = Duration(seconds: 30);

typedef CallPerson = ({String id, String name});

/// What is on screen now; [announceSerial] moves only when [announceJoined] is new to a screen reader.
class CallArrivals {
  const CallArrivals({
    this.joined = const [],
    this.left = const [],
    this.announceJoined = const [],
    this.announceSerial = 0,
  });

  final List<CallPerson> joined;
  final List<CallPerson> left;
  final List<CallPerson> announceJoined;
  final int announceSerial;

  @override
  bool operator ==(Object other) =>
      other is CallArrivals &&
      other.announceSerial == announceSerial &&
      listEquals(other.joined, joined) &&
      listEquals(other.left, left);

  @override
  int get hashCode =>
      Object.hash(announceSerial, Object.hashAll(joined), Object.hashAll(left));
}

/// "Kiki joined", "Kiki and Taka joined", "Kiki and 3 others joined".
String callArrivalLine(List<CallPerson> people, String verb) {
  final names = [for (final p in people) p.name];
  return switch (names.length) {
    1 || 2 => '${names.join(' and ')} $verb',
    final n => '${names.first} and ${n - 1} others $verb',
  };
}

/// The shortest a name is cut to, and the shortest two are before "1 other" is tried.
const int _nameKept = 3;
const int _pairKept = 6;

/// The fullest form of [callArrivalLine] that [fits], with names shortened and
/// two people becoming "Kiki and 1 other"; null where no name fits at all.
String? callArrivalFit(
  List<CallPerson> people,
  String verb,
  bool Function(String line) fits,
) {
  String? shortened(
    List<String> names,
    String Function(List<String>) line, [
    int least = _nameKept,
  ]) {
    final longest = names.map((n) => n.characters.length).reduce(math.max);
    for (var keep = math.max(longest, least); keep >= least; keep--) {
      final said = line([for (final name in names) _cut(name, keep)]);
      if (fits(said)) return said;
    }
    return null;
  }

  final first = people.first.name;
  if (people.length == 1) return shortened([first], (n) => '${n[0]} $verb');
  if (people.length > 2) {
    return shortened([
      first,
    ], (n) => '${n[0]} and ${people.length - 1} others $verb');
  }
  final both = [first, people[1].name];
  String pair(List<String> n) => '${n[0]} and ${n[1]} $verb';
  return shortened(both, pair, _pairKept) ??
      shortened([first], (n) => '${n[0]} and 1 other $verb') ??
      shortened(both, pair);
}

String _cut(String name, int keep) => name.characters.length <= keep + 1
    ? name
    : '${name.characters.take(keep).toString().trimRight()}\u2026';

class _Reading {
  _Reading(this.channelId, this.live, this.others);

  factory _Reading.of(VoiceState s) => _Reading(
    s.channelId,
    s.state == VoiceSessionState.connected && !s.rejoining && !s.reconnecting,
    {
      // The `/tts` voice is a sound somebody asked for, not somebody arriving.
      for (final p in s.participants)
        if (!p.isLocal && !p.isSpeechSynth) p.identity: p.name,
    },
  );

  final String? channelId;
  final bool live;
  final Map<String, String> others;

  @override
  bool operator ==(Object other) =>
      other is _Reading &&
      other.channelId == channelId &&
      other.live == live &&
      mapEquals(other.others, others);

  @override
  int get hashCode =>
      Object.hash(channelId, live, Object.hashAllUnordered(others.keys));
}

final callArrivalsProvider =
    NotifierProvider.autoDispose<CallArrivalsNotifier, CallArrivals>(
      CallArrivalsNotifier.new,
    );

class CallArrivalsNotifier extends AutoDisposeNotifier<CallArrivals> {
  String? _channelId;

  /// Null while this device is not live in a call.
  Map<String, String>? _known;
  Set<String> _remembered = const {};
  final _flaps = FlapGate();
  final _leaving = <String, Timer>{};
  Timer? _settle;
  Timer? _remember;
  Timer? _joinedShown;
  Timer? _leftShown;
  int _claimed = 0;

  @override
  CallArrivals build() {
    ref.onDispose(_cancelAll);
    _cancelAll();
    final first = _Reading.of(ref.read(voiceControllerProvider));
    _channelId = first.channelId;
    _known = first.live ? first.others : null;
    // Opened in the middle of my own outage, the list still shows who was here before it.
    _remembered = first.live ? const {} : {...first.others.keys};
    _claimed = 0;
    _settleForTheRestOf(ref.read(voiceControllerProvider).joinedAt);
    ref.listen(
      voiceControllerProvider.select(_Reading.of),
      (_, next) => _observe(next),
    );
    return const CallArrivals();
  }

  /// True once per announcement, so two views of the same call do not read it out twice.
  bool claimAnnouncement(int serial) {
    if (serial <= _claimed) return false;
    _claimed = serial;
    return true;
  }

  /// Opened just after a join, the roster may still be filling up.
  void _settleForTheRestOf(DateTime? joinedAt) {
    if (_known == null || joinedAt == null) return;
    final left = kArrivalSettle - clock.now().difference(joinedAt);
    if (left > Duration.zero) _settle = Timer(left, () => _settle = null);
  }

  void _observe(_Reading next) {
    if (next.channelId != _channelId) {
      _channelId = next.channelId;
      _interrupt();
      _remembered = const {};
      _flaps.clear();
      _clearNotices();
    }
    if (!next.live) return _interrupt();
    final known = _known;
    if (known == null) {
      // Back, or newly in: the room fills in over a few seconds.
      _settle = Timer(kArrivalSettle, () => _settle = null);
      _remember?.cancel();
      _remember = Timer(kArrivalRemember, () => _remembered = const {});
      _known = next.others;
      return;
    }
    _known = next.others;
    if (_settle != null) return;
    final arrived = <CallPerson>[];
    for (final MapEntry(key: id, value: name) in next.others.entries) {
      if (known.containsKey(id)) continue;
      final pending = _leaving.remove(id);
      if (pending != null) {
        pending.cancel();
      } else if (!_remembered.contains(id) && _flaps.joined(id)) {
        arrived.add((id: id, name: name));
      }
    }
    for (final MapEntry(key: id, value: name) in known.entries) {
      if (next.others.containsKey(id)) continue;
      _leaving[id] = Timer(
        kArrivalLeaveGrace,
        () => _gone((id: id, name: name)),
      );
    }
    if (arrived.isNotEmpty) _announceJoined(arrived);
  }

  void _interrupt() {
    // Added to, never replaced: a second drop finds a list that may still be filling up.
    _remember?.cancel();
    final known = _known;
    if (known != null) {
      _remembered = {..._remembered, ...known.keys, ..._leaving.keys};
    }
    _known = null;
    _settle?.cancel();
    _settle = null;
    for (final timer in _leaving.values) {
      timer.cancel();
    }
    _leaving.clear();
  }

  /// The chimes' own limit: past it a call is a crowd and its comings and goings are noise.
  bool get _crowded =>
      (_known?.length ?? 0) + 1 > soundsDisabledAboveParticipants;

  void _announceJoined(List<CallPerson> people) {
    if (_crowded) return;
    final ids = {for (final p in people) p.id};
    _joinedShown?.cancel();
    _joinedShown = Timer(kArrivalShown, () => state = _with(joined: const []));
    state = CallArrivals(
      joined: [
        for (final p in state.joined)
          if (!ids.contains(p.id)) p,
        ...people,
      ],
      left: [
        for (final p in state.left)
          if (!ids.contains(p.id)) p,
      ],
      announceJoined: people,
      announceSerial: state.announceSerial + 1,
    );
  }

  void _gone(CallPerson person) {
    _leaving.remove(person.id);
    // Seen to leave, so coming back is an arrival even inside [kArrivalRemember].
    _remembered = {..._remembered}..remove(person.id);
    if (!_flaps.left(person.id) || _crowded) return;
    _leftShown?.cancel();
    _leftShown = Timer(kArrivalShown, () => state = _with(left: const []));
    state = _with(
      joined: [
        for (final p in state.joined)
          if (p.id != person.id) p,
      ],
      left: [...state.left, person],
    );
  }

  CallArrivals _with({List<CallPerson>? joined, List<CallPerson>? left}) =>
      CallArrivals(
        joined: joined ?? state.joined,
        left: left ?? state.left,
        announceJoined: state.announceJoined,
        announceSerial: state.announceSerial,
      );

  void _clearNotices() {
    _joinedShown?.cancel();
    _leftShown?.cancel();
    state = _with(joined: const [], left: const []);
  }

  void _cancelAll() {
    for (final timer in [
      ..._leaving.values,
      ?_settle,
      ?_remember,
      ?_joinedShown,
      ?_leftShown,
    ]) {
      timer.cancel();
    }
    _leaving.clear();
    _settle = null;
  }
}

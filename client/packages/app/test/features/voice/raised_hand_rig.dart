// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A scripted call against a server that keeps hands the way the real one does: a raise puts the
/// hand on the person in the room, and a connection that comes back has none.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_health.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/fake_voice.dart';

const handCall = 'c1';

VoiceParticipant handPerson(
  String name, {
  bool local = false,
  bool speaking = false,
  int? hand,
}) => VoiceParticipant(
  identity: 'u-$name',
  name: name,
  isSpeaking: speaking,
  isMuted: false,
  isLocal: local,
  isScreenSharing: false,
  handRaisedAt: hand,
);

class HandRig {
  late FakeVoiceController voice;
  final restarting = ValueNotifier(false);

  /// `true` for a raise and `false` for a lowering, as this device sent them.
  final sent = <bool>[];

  /// What the next changes are answered with in place of success.
  final refusals = <(int, String)>[];

  /// The `code` that goes with each of [refusals].
  String? refusalCode;
  int _clock = 1000;

  late final overrides = <Override>[
    apiProvider.overrideWith((ref) => testApi(_answer)),
    voiceControllerProvider.overrideWith(
      (ref) => voice = FakeVoiceController(ref, initial: call()),
    ),
    voiceRestartingProvider.overrideWith((ref) => ListenableState(restarting)),
  ];

  static VoiceState call({
    int? mine,
    bool speaking = false,
    List<VoiceParticipant>? others,
    bool rejoining = false,
    String channelId = handCall,
    bool micOpen = true,
  }) => VoiceState(
    channelId: channelId,
    microphoneEnabled: micOpen,
    state: VoiceSessionState.connected,
    rejoining: rejoining,
    participants: [
      handPerson('Me', local: true, speaking: speaking, hand: mine),
      ...others ?? [handPerson('Ada'), handPerson('Bo')],
    ],
  );

  /// This device's own hand as the room shows it.
  int? get mine =>
      voice.state.participants.firstWhere((p) => p.isLocal).handRaisedAt;

  /// Another roster with this device's own hand and voice left as they are.
  void others(List<VoiceParticipant> people) =>
      voice.show(call(mine: mine, others: people));

  void speak(bool speaking, {bool micOpen = true}) =>
      voice.show(call(mine: mine, speaking: speaking, micOpen: micOpen));

  Future<http.Response> _answer(http.Request request) async {
    if (request.url.path != '/channels/$handCall/voice/hand') {
      return http.Response('{}', 404);
    }
    final raised = (jsonDecode(request.body) as Map)['raised'] as bool;
    sent.add(raised);
    if (refusals.isNotEmpty) {
      final (status, said) = refusals.removeAt(0);
      return http.Response(
        jsonEncode({'error': said, 'code': ?refusalCode}),
        status,
        headers: const {'content-type': 'application/json'},
      );
    }
    voice.show(call(mine: raised ? mine ?? _clock++ : null));
    return http.Response('', 204);
  }
}

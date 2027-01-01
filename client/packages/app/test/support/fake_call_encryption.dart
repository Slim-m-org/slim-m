// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call's encryption set by hand, for tests of what the screens show of it.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' show VoiceToken;
import 'package:slimm_app/src/features/voice/providers/call_check_words.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption_state.dart';

import '../features/voice/voice_controller_harness.dart' show voiceApi;

const fakeCheckWords = ['harbor', 'velvet', 'orange', 'tunnel', 'glimpse'];

class FakeCallEncryption extends CallEncryptionController {
  FakeCallEncryption([this._first = const CallEncryptionState()]);

  final CallEncryptionState _first;
  final agreed = <String>[];

  @override
  CallEncryptionState build() => _first;

  /// A join whose token says nothing of encryption leaves the state set here alone.
  @override
  bool concerns(String channelId, VoiceToken token) => token.call != null;

  void show(CallEncryptionState next) => state = next;

  @override
  void agreeTo(String channelId) => agreed.add(channelId);
}

/// [fake] in place of the real keys, and words that need no 64 MiB.
List<Override> fakeEncryption(FakeCallEncryption fake) => [
  callEncryptionProvider.overrideWith(() => fake),
  checkWordsMakerProvider.overrideWithValue((_) async => fakeCheckWords),
];

/// An encrypted call in [channelId] with [people] besides this account.
CallEncryptionState encryptedCall({
  String channelId = 'channel-1',
  CallEncryptionPhase phase = CallEncryptionPhase.encrypted,
  Set<String> people = const {'alice'},
  Set<String> cannotDecrypt = const {},
  Set<String> waiting = const {},
  Set<String> listsDiffer = const {},
  Set<String> keptOut = const {},
  bool isDeaf = false,
}) => CallEncryptionState(
  phase: phase,
  channelId: channelId,
  people: people,
  cards: {'own', ...people},
  cannotDecrypt: cannotDecrypt,
  waiting: waiting,
  listsDiffer: listsDiffer,
  keptOut: keptOut,
  isDeaf: isDeaf,
);

/// [voiceApi] whose server refuses every join with [code].
http.Client refusingVoiceApi(String code) => voiceApiExcept('/voice/token', {
  'error': 'the words of the server',
  'code': code,
}, status: 409);

/// [voiceApi] in a Space that writes transcripts when somebody asks, for an encrypted call.
http.Client transcribingVoiceApi() => voiceApiExcept('/voice/call-audio', {
  'session': null,
  'startable': <Object>[],
  'transcription': 'on_request',
  'transcribable': false,
});

/// [voiceApi] that answers what ends in [path] with [body] instead.
http.Client voiceApiExcept(String path, Object body, {int status = 200}) {
  final rest = voiceApi();
  return MockClient((request) async {
    if (request.url.path.endsWith(path)) {
      return http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );
    }
    return _passOn(rest, request);
  });
}

/// [there] behind a server that answers nothing while [isAway].
http.Client absentVoiceApi(http.Client there, bool Function() isAway) =>
    MockClient(
      (request) => isAway()
          ? throw http.ClientException('no route')
          : _passOn(there, request),
    );

/// A request can be sent only once, and [request] was.
Future<http.Response> _passOn(http.Client to, http.Request request) async {
  final again = http.Request(request.method, request.url)
    ..headers.addAll(request.headers)
    ..bodyBytes = request.bodyBytes;
  return http.Response.fromStream(await to.send(again));
}

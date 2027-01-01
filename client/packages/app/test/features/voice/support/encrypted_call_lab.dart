// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An encrypted call of the app's own code against a server and a media side that only answer.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show Ed25519, SimpleKeyPair;
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_proof.dart';
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption_state.dart';
import 'package:slimm_app/src/features/voice/providers/encrypted_before.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_call_keys/call_keys.dart';
import 'package:slimm_data/data.dart' as data;
import 'package:slimm_platform/testing.dart';
import 'package:slimm_rtc/rtc.dart';

import '../voice_controller_harness.dart' hide tokens;

const annId = '00000000-0000-4000-8000-000000000001';
const bobId = '00000000-0000-4000-8000-000000000002';
const channelId = 'c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1';
const otherId = 'c2c2c2c2-c2c2-42c2-82c2-c2c2c2c2c2c2';
const callId = 'cacacaca-caca-4aca-8aca-cacacacacaca';

/// Writes down the orders instead of asking WebRTC.
class WrittenSeal extends CallSeal {
  final orders = <String>[];

  @override
  void useOwnKey(int slot, Uint8List key) => orders.add('own $slot');
  @override
  void clearOwnSlot(int slot, Uint8List noise) => orders.add('own noise $slot');
  @override
  void setKey(String userId, int slot, Uint8List key) =>
      orders.add('key $userId $slot');
  @override
  void clearSlot(String userId, int slot, Uint8List noise) =>
      orders.add('noise $userId $slot');
}

List<int> _uuid(String id) => [
  for (var i = 0; i < 32; i += 2)
    int.parse(id.replaceAll('-', '').substring(i, i + 2), radix: 16),
];

/// One app and what it talks to; [start] makes it, and makes it anew as after a restart.
class EncryptedCallLab {
  /// Loads the crypto once and clears up after each test of the file.
  EncryptedCallLab() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUpAll(_load);
    tearDown(harness.dispose);
  }

  late CallCrypto crypto;
  late SimpleKeyPair serverKey;
  late String serverPublic;
  late Map<String, Object?> bobsCard;
  late String bobsCardId;
  late CallKeyPair bobsPair;

  Future<void> _load() async {
    crypto = await CallCrypto.load();
    serverKey = await Ed25519().newKeyPairFromSeed(List.filled(32, 7));
    serverPublic = base64.encode((await serverKey.extractPublicKey()).bytes);
    bobsPair = crypto.newPair();
    final card = CallCard(
      call: Uint8List.fromList(_uuid(callId)),
      channel: Uint8List.fromList(_uuid(channelId)),
      subject: Uint8List.fromList(_uuid(bobId)),
      app: CallCard.installedApp,
      boxPublic: bobsPair.public,
    ).encode();
    final vouch = await Ed25519().sign([
      ...ascii.encode('slim-m call card vouch v1\u0000'),
      ...card,
    ], keyPair: serverKey);
    bobsCardId = cardIdOf(
      card,
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    bobsCard = {
      'user_id': bobId,
      'card_id': bobsCardId,
      'card': base64.encode(card),
      'vouch': base64.encode(vouch.bytes),
      'number': 0,
    };
  }

  final harness = VoiceHarness();

  late List<http.Request> requests;
  late FakeSession session;
  late WrittenSeal seal;
  late StreamController<ServerEvent> events;
  late StreamController<data.Channel?> rows;
  late VoiceController controller;

  /// What the server says of the next call; null as with the switch off.
  late Map<String, Object?>? call;
  late List<Map<String, Object?>> people;

  /// Answers in the server's place where it gives something, after [requests] has the request.
  FutureOr<http.Response?> Function(http.Request request)? instead;

  data.Channel channelRow(String id, String kind, [String? members]) =>
      data.Channel(
        id: id,
        name: 'us',
        kind: kind,
        position: 0,
        createdAt: 0,
        cursor: 0,
        lastReadSeq: 0,
        mentionedSeq: 0,
        slowModeSeconds: 0,
        isPersonalSpace: false,
        joinMuted: false,
        dmMemberIds: members,
      );

  data.Channel row({List<String> members = const [bobId]}) =>
      channelRow(channelId, 'dm', [annId, ...members].join(','));

  http.Response _json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );

  Future<http.Response> _answer(http.Request request) async {
    requests.add(request);
    if (await instead?.call(request) case final other?) return other;
    final path = request.url.path;
    if (path.endsWith('/voice/token')) {
      return _json({
        'url': 'wss://sfu.example.com',
        'room': 'r',
        'token': 'jwt',
        'expires_at': 0,
        'can_publish': true,
        if (request.url.queryParameters['automatic'] == 'true')
          'comeback_checked': true,
        'call': ?call,
      });
    }
    if (path.endsWith('/voice/heartbeat')) {
      if (request.method == 'DELETE') return http.Response('', 204);
      return request.url.queryParameters.containsKey('card_id')
          ? _json({
              'known': true,
              'replaced': false,
              'complete': true,
              'numbers': <Object>[],
            })
          : http.Response('', 204);
    }
    if (path.contains('/voice/card') || path.contains('/voice/keys')) {
      return _json({
        'call_id': callId,
        'people': people,
        'keys': <Object>[],
        'complete': true,
      });
    }
    return http.Response('{}', 404);
  }

  void start(
    FakeAsync async, {
    int? version = 1,
    bool hasServerKey = true,
    bool knowsChannel = true,
    List<String> before = const [],
  }) {
    SharedPreferences.setMockInitialValues({encryptedBeforeKey(annId): before});
    requests = [];
    people = [];
    instead = null;
    call = {'call_id': callId, 'encrypted': true};
    session = FakeSession();
    seal = WrittenSeal();
    events = StreamController.broadcast();
    rows = StreamController();
    if (knowsChannel) rows.add(row());
    final keys = InMemoryKeyStore();
    if (hasServerKey) {
      unawaited(
        keys.put(
          identityHandleFor(Uri.parse('http://localhost:8080')),
          serverPublic,
        ),
      );
    }
    controller = harness.controllerWith(
      session,
      MockClient(_answer),
      extraOverrides: [
        sessionProvider.overrideWithValue(
          SessionStore(
            tokens: const TokenPair(
              userId: annId,
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: 0,
            ),
          ),
        ),
        keyStoreProvider.overrideWithValue(keys),
        liveEventsProvider.overrideWithValue(events.stream),
        channelByIdProvider(channelId).overrideWith((_) => rows.stream),
        channelByIdProvider(
          otherId,
        ).overrideWith((_) => Stream.value(channelRow(otherId, 'voice'))),
        callEncryptionVersionProvider.overrideWithValue(version),
        callCryptoProvider.overrideWith((_) => crypto),
        callSealProvider.overrideWithValue(() => seal),
      ],
    );
    async.flushMicrotasks();
  }

  CallEncryptionState shown() => harness.container.read(callEncryptionProvider);

  List<String>? kept(FakeAsync async) {
    List<String>? ids;
    unawaited(
      SharedPreferences.getInstance().then(
        (prefs) => ids = prefs.getStringList(encryptedBeforeKey(annId)),
      ),
    );
    async.flushMicrotasks();
    return ids;
  }

  void join(FakeAsync async, [String channel = channelId]) {
    unawaited(controller.join(channel));
    async.flushMicrotasks();
    if (session.state == VoiceSessionState.connected) {
      session.emitState(VoiceSessionState.connected);
    }
    async.flushMicrotasks();
  }

  Iterable<http.Request> to(String method, String end) =>
      requests.where((r) => r.method == method && r.url.path.endsWith(end));

  void run(String name, void Function(FakeAsync async) body) =>
      test(name, () => fakeAsync(body));
}

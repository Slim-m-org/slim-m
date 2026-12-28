// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which calls this app encrypts, which it stays out of, and how one ends that it cannot go on encrypting.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show Ed25519, SimpleKeyPair;
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_proof.dart';
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption_state.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_call_keys/call_keys.dart';
import 'package:slimm_data/data.dart' as data;
import 'package:slimm_platform/testing.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart' hide tokens;

const _me = '00000000-0000-4000-8000-000000000001';
const _bob = '00000000-0000-4000-8000-000000000002';
const _channel = 'c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1';
const _other = 'c2c2c2c2-c2c2-42c2-82c2-c2c2c2c2c2c2';
const _callId = 'cacacaca-caca-4aca-8aca-cacacacacaca';

/// Writes down the orders instead of asking WebRTC.
class _Seal extends CallSeal {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CallCrypto crypto;
  late SimpleKeyPair serverKey;
  late String serverPublic;
  late Map<String, Object?> bobsCard;
  late String bobsCardId;

  setUpAll(() async {
    crypto = await CallCrypto.load();
    serverKey = await Ed25519().newKeyPairFromSeed(List.filled(32, 7));
    serverPublic = base64.encode((await serverKey.extractPublicKey()).bytes);
    final card = CallCard(
      call: Uint8List.fromList(_uuid(_callId)),
      channel: Uint8List.fromList(_uuid(_channel)),
      subject: Uint8List.fromList(_uuid(_bob)),
      app: CallCard.installedApp,
      boxPublic: crypto.newPair().public,
    ).encode();
    final vouch = await Ed25519().sign([
      ...ascii.encode('slim-m call card vouch v1\u0000'),
      ...card,
    ], keyPair: serverKey);
    bobsCardId = cardIdOf(
      card,
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    bobsCard = {
      'user_id': _bob,
      'card_id': bobsCardId,
      'card': base64.encode(card),
      'vouch': base64.encode(vouch.bytes),
      'number': 0,
    };
  });

  final harness = VoiceHarness();
  tearDown(harness.dispose);

  late List<http.Request> requests;
  late FakeSession session;
  late _Seal seal;
  late StreamController<ServerEvent> events;
  late StreamController<data.Channel?> rows;
  late VoiceController controller;

  /// What the server says of the next call; null as with the switch off.
  late Map<String, Object?>? call;
  late List<Map<String, Object?>> people;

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

  data.Channel row({List<String> members = const [_bob]}) =>
      channelRow(_channel, 'dm', [_me, ...members].join(','));

  http.Response json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );

  Future<http.Response> answer(http.Request request) async {
    requests.add(request);
    final path = request.url.path;
    if (path.endsWith('/voice/token')) {
      return json({
        'url': 'wss://sfu.example.com',
        'room': 'r',
        'token': 'jwt',
        'expires_at': 0,
        'can_publish': true,
        'call': ?call,
      });
    }
    if (path.endsWith('/voice/heartbeat')) {
      if (request.method == 'DELETE') return http.Response('', 204);
      return request.url.queryParameters.containsKey('card_id')
          ? json({
              'known': true,
              'replaced': false,
              'complete': true,
              'numbers': <Object>[],
            })
          : http.Response('', 204);
    }
    if (path.contains('/voice/card') || path.contains('/voice/keys')) {
      return json({
        'call_id': _callId,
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
  }) {
    requests = [];
    people = [];
    call = {'call_id': _callId, 'encrypted': true};
    session = FakeSession();
    seal = _Seal();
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
      MockClient(answer),
      extraOverrides: [
        sessionProvider.overrideWithValue(
          SessionStore(
            tokens: const TokenPair(
              userId: _me,
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: 0,
            ),
          ),
        ),
        keyStoreProvider.overrideWithValue(keys),
        liveEventsProvider.overrideWithValue(events.stream),
        channelByIdProvider(_channel).overrideWith((_) => rows.stream),
        channelByIdProvider(
          _other,
        ).overrideWith((_) => Stream.value(channelRow(_other, 'voice'))),
        callEncryptionVersionProvider.overrideWithValue(version),
        callCryptoProvider.overrideWith((_) => crypto),
        callSealProvider.overrideWithValue(() => seal),
      ],
    );
    async.flushMicrotasks();
  }

  CallEncryptionState shown() => harness.container.read(callEncryptionProvider);

  void join(FakeAsync async, [String channel = _channel]) {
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

  run('an encrypted call is sealed, with the first key in before it joins', (
    async,
  ) {
    start(async);
    join(async);
    expect(to('POST', '/token').single.url.queryParameters['encryption'], '1');
    expect(session.seal, same(seal));
    expect(seal.orders, ['own 1']);
    expect(shown().phase, CallEncryptionPhase.encrypted);
  });

  run('a server that says nothing gets the call it always got', (async) {
    start(async);
    call = null;
    join(async);
    expect(session.state, VoiceSessionState.connected);
    expect(session.seal, isNull);
    expect(seal.orders, isEmpty);
    expect(to('POST', '/heartbeat').single.url.queryParameters, isEmpty);
    expect(shown(), const CallEncryptionState());
  });

  run('an app that cannot encrypt asks as it always did', (async) {
    start(async, version: null);
    call = null;
    join(async);
    expect(to('POST', '/token').single.url.queryParameters, isEmpty);
  });

  run('heartbeats and the goodbye name the card', (async) {
    start(async);
    join(async);
    unawaited(controller.leave());
    async.flushMicrotasks();
    final beat = to('POST', '/heartbeat').first.url.queryParameters['card_id'];
    expect(beat, hasLength(64));
    expect(
      to('DELETE', '/heartbeat').single.url.queryParameters['card_id'],
      beat,
    );
  });

  run('once the room is gone the keys are noise and nothing is shown', (async) {
    start(async);
    join(async);
    unawaited(controller.leave());
    async.flushMicrotasks();
    seal.onClosed!();
    expect(seal.orders.last, 'own noise 1');
    expect(shown(), const CallEncryptionState());
  });

  group('is not joined', () {
    void refused(String why, FakeAsync async) {
      join(async);
      async.elapse(const Duration(seconds: 6));
      expect(session.state, VoiceSessionState.idle);
      expect(controller.state.error, contains(why));
      expect(shown().phase, CallEncryptionPhase.notPossible);
      expect(shown().reason, contains(why));
    }

    run('without the key of the Space', (async) {
      start(async, hasServerKey: false);
      refused('has not checked this Space', async);
    });

    run('while the app does not know the conversation', (async) {
      start(async, knowsChannel: false);
      refused('does not know the conversation', async);
    });

    run('by an app that cannot encrypt', (async) {
      start(async, version: null);
      refused('cannot join end-to-end encrypted calls', async);
    });
  });

  group('a normal call', () {
    void normal(String because) => call = {
      'call_id': _callId,
      'encrypted': false,
      'normal_because': because,
    };

    void expectAsked(FakeAsync async) {
      expect(shown().phase, CallEncryptionPhase.askFirst);
      expect(controller.state.error, contains("isn't end-to-end encrypted"));
    }

    run('between two people waits for a yes, then joins without a seal', (
      async,
    ) {
      start(async);
      normal('app');
      join(async);
      expect(session.state, VoiceSessionState.idle);
      expectAsked(async);
      harness.container.read(callEncryptionProvider.notifier).agreeTo(_channel);
      join(async);
      expect(
        to('POST', '/token').last.url.queryParameters['not_encrypted'],
        'true',
      );
      expect(session.state, VoiceSessionState.connected);
      expect(session.seal, isNull);
      expect(shown().phase, CallEncryptionPhase.off);
      expect(shown().normalBecause, NormalCallReason.app);
    });

    run('never follows an encrypted one unasked, whatever the reason', (async) {
      start(async);
      join(async);
      normal('space');
      session
        ..seal = null
        ..emitState(VoiceSessionState.idle);
      join(async);
      expect(session.seal, isNull);
      expectAsked(async);
    });

    run('is asked about where a moderator moves an encrypted one', (async) {
      start(async);
      join(async);
      normal('channel');
      harness.container.read(callEncryptionProvider.notifier).movesTo(_other);
      unawaited(controller.joinMoved(_other));
      async.flushMicrotasks();
      expectAsked(async);
    });

    run('in a channel is joined as before', (async) {
      start(async);
      normal('channel');
      join(async, _other);
      expect(session.state, VoiceSessionState.connected);
      expect(session.seal, isNull);
    });
  });

  group('people', () {
    void bobComes() => events.add(
      CallKeysChanged(
        channelId: _channel,
        callId: _callId,
        news: CallCardAdded(
          person: CallPerson.tryParse(Map<String, dynamic>.from(bobsCard))!,
        ),
      ),
    );

    Iterable<http.Request> keysSent() => to('POST', '/voice/keys');

    run('a member gets a new key, and lacks theirs until it comes', (async) {
      start(async);
      join(async);
      people = [bobsCard];
      bobComes();
      async.elapse(const Duration(seconds: 1));
      expect(keysSent().last.body, contains(bobsCardId));
      expect(shown().waiting, {_bob});
      expect(shown().phase, CallEncryptionPhase.waitingForKeys);
      async.elapse(const Duration(seconds: 5));
      expect(shown().waiting, isEmpty);
      expect(shown().cannotDecrypt, {_bob});
    });

    run('somebody who is no member gets no key until they are one', (async) {
      start(async);
      rows.add(row(members: []));
      join(async);
      people = [bobsCard];
      bobComes();
      async.elapse(const Duration(seconds: 1));
      expect(keysSent().where((r) => r.body.contains(bobsCardId)), isEmpty);
      expect(shown().cannotDecrypt, {_bob});
      rows.add(row());
      async.elapse(const Duration(seconds: 1));
      expect(keysSent().last.body, contains(bobsCardId));
    });

    run('a member who leaves is followed by a new key of our own', (async) {
      start(async);
      join(async);
      people = [bobsCard];
      bobComes();
      async.elapse(const Duration(seconds: 15));
      seal.orders.clear();
      people = [];
      events.add(
        CallKeysChanged(
          channelId: _channel,
          callId: _callId,
          news: CallCardGone(userId: _bob, cardId: bobsCardId),
        ),
      );
      async.elapse(const Duration(seconds: 2));
      expect(seal.orders.where((o) => RegExp(r'^own \d').hasMatch(o)), [
        hasLength(5),
      ]);
    });

    run('nobody heard: one new join by itself, then a button', (async) {
      start(async);
      join(async);
      people = [bobsCard];
      bobComes();
      async.elapse(const Duration(seconds: 11));
      expect(to('POST', '/token'), hasLength(2));
      async.elapse(const Duration(seconds: 30));
      expect(to('POST', '/token'), hasLength(2));
      expect(shown().isDeaf, isTrue);
    });

    run('one turned away because their app cannot encrypt is named', (async) {
      start(async);
      join(async);
      events.add(
        const CallKeysChanged(
          channelId: _channel,
          callId: _callId,
          news: CallKeptOut(userId: _bob),
        ),
      );
      async.flushMicrotasks();
      expect(shown().keptOut, {_bob});
    });
  });

  group('the call ends', () {
    run('when something could not be encrypted, and says so', (async) {
      start(async);
      join(async);
      seal.onBroken!(const CallKeyMissing());
      async.elapse(const Duration(seconds: 1));
      expect(session.leaveCalls, 1);
      expect(controller.state.state, VoiceSessionState.failed);
      expect(controller.state.error, contains('could not encrypt'));
      expect(shown().phase, CallEncryptionPhase.notPossible);
      expect(to('DELETE', '/heartbeat'), hasLength(1));
      expect(seal.orders.last, 'own noise 1');
    });

    run('and its room too, when joining again is refused', (async) {
      start(async);
      join(async);
      call = {'call_id': _callId, 'encrypted': false, 'normal_because': 'app'};
      unawaited(
        harness.container
            .read(callEncryptionProvider.notifier)
            .host!
            .joinAgain(_channel),
      );
      async.elapse(const Duration(seconds: 1));
      expect(session.leaveCalls, 1);
      expect(session.state, isNot(VoiceSessionState.connected));
      expect(shown().phase, CallEncryptionPhase.askFirst);
    });

    run('without a word on encryption once the connection is lost', (async) {
      start(async);
      join(async);
      session.emitState(VoiceSessionState.failed);
      async.flushMicrotasks();
      expect(shown(), const CallEncryptionState());
      expect(seal.orders.last, 'own noise 1');
    });

    run('when the account joins on another device, and stays ended', (async) {
      start(async);
      join(async);
      final mine = to('POST', '/heartbeat').first;
      events.add(
        CallKeysChanged(
          channelId: _channel,
          callId: _callId,
          news: CallCardAdded(
            person: CallPerson.tryParse({...bobsCard, 'user_id': _me})!,
            replaces: mine.url.queryParameters['card_id'],
          ),
        ),
      );
      async.elapse(const Duration(minutes: 2));
      expect(session.leaveCalls, 1);
      expect(controller.state.error, contains('another device'));
      expect(to('POST', '/token'), hasLength(1));
    });
  });
}

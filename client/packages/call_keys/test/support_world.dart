// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A made-up server and as many apps as a test wants, on a made-up clock. Its answers follow
/// `crates/slimm-server/src/voice/encrypted_calls.rs`; media is a table of who has which key.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_call_keys/call_keys.dart';
import 'package:slimm_call_keys/src/call_card.dart';
import 'package:sodium/sodium_sumo.dart';

const callId = 'cacacaca-caca-4aca-8aca-cacacacacaca';
const channelId = 'c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1';

String userNamed(int n) =>
    '00000000-0000-4000-8000-${n.toRadixString(16).padLeft(12, '0')}';

class _Holder {
  _Holder(this.person);

  final CallPerson person;
  int number = 0;
}

class World {
  World(this.async, this.sodium, this.crypto)
    : signer = sodium.crypto.sign.keyPair();

  final FakeAsync async;
  final SodiumSumo sodium;
  final CallCrypto crypto;
  final KeyPair signer;
  final apps = <FakeApp>[];

  /// By member, as the real server has them.
  final holders = <String, _Holder>{};
  final sealed = <(String, String), Uint8List>{};
  bool isComplete = true;
  bool losesEvents = false;
  Duration cardDelay = const Duration(milliseconds: 10);

  /// What the network does to a request or an event; false loses it.
  bool Function() arrives = () => true;
  Duration Function() delay = () => const Duration(milliseconds: 20);

  /// Every key message that passed the server, by receiving card.
  int boxes = 0;

  FakeApp app(
    int n, {
    bool Function(String)? mayBeHere,
    bool isSecondTry = false,
  }) {
    final app = FakeApp(this, userNamed(n), mayBeHere, isSecondTry);
    apps.add(app);
    return app;
  }

  FakeApp joins(int n) => app(n)..session.start();

  void pass(Duration time) => async.elapse(time);

  /// Every app's heartbeat, as every 15 seconds.
  void beat() {
    for (final app in apps.where((app) => app.end == null && !app.isGone)) {
      final mine = holders[app.user];
      final isKnown = mine?.person.cardId == app.session.cardId;
      app.session.onPulse(
        CallPulse(
          isKnown: isKnown,
          isReplaced: mine != null && !isKnown,
          isComplete: isComplete,
          numbers: {
            if (isKnown)
              for (final h in holders.values) h.person.cardId: h.number,
          },
        ),
      );
    }
  }

  void restart() {
    holders.clear();
    sealed.clear();
    isComplete = false;
  }

  Uint8List vouchFor(Uint8List card) => sodium.crypto.sign.detached(
    message: Uint8List.fromList([
      ...ascii.encode('slim-m call card vouch v1\u0000'),
      ...card,
    ]),
    secretKey: signer.secretKey,
  );

  CallPerson personFor(String user, Uint8List card) => CallPerson(
    userId: user,
    cardId: hexOf(cardIdOf(card)),
    card: card,
    vouch: vouchFor(card),
  );

  /// The server's word that [user] is out.
  void leaves(String user) {
    final gone = holders.remove(user);
    sealed.removeWhere((ends, _) => ends.$1 == user || ends.$2 == user);
    if (gone == null) return;
    tell(holders.keys, CallCardGone(userId: user, cardId: gone.person.cardId));
  }

  void tell(Iterable<String> users, CallKeyNews news, {bool isLasting = true}) {
    for (final user in users.toList()) {
      if (!isLasting && (losesEvents || !arrives())) continue;
      for (final app in apps.where((app) => app.user == user && !app.isGone)) {
        Timer(
          isLasting ? cardDelay : delay(),
          () => app.session.onNews(callId, news),
        );
      }
    }
  }

  CallKeysState stateFor(String user) => CallKeysState(
    callId: callId,
    people: [
      for (final h in holders.values)
        CallPerson(
          userId: h.person.userId,
          cardId: h.person.cardId,
          card: h.person.card,
          vouch: h.person.vouch,
          number: h.number,
        ),
    ],
    keys: [
      for (final MapEntry(key: (from, to), :value) in sealed.entries)
        if (to == user && holders.containsKey(from))
          SealedCallKey(cardId: holders[from]!.person.cardId, sealed: value),
    ],
    isComplete: isComplete,
  );
}

/// One app: its session, its requests, and the keys its media would have.
class FakeApp implements CallKeyServer, CallFrameKeys {
  FakeApp(this.world, this.user, bool Function(String)? mayBeHere, bool again) {
    session = CallKeySession(
      crypto: world.crypto,
      server: this,
      frames: this,
      place: CallPlace(
        callId: callId,
        channelId: channelId,
        userId: user,
        serverKey: world.signer.publicKey,
        mayBeHere: mayBeHere,
        isSecondTry: again,
      ),
      onEnd: (why) => end = why,
      onKeptOut: keptOut.add,
    );
  }

  final World world;
  final String user;
  late final CallKeySession session;
  CallKeyEnd? end;
  bool isGone = false;
  final keptOut = <String>[];

  /// This app's key slots, the slot in use, and what it holds of others.
  final own = <int, String>{};
  int? inUse;
  final theirs = <(String, int), String>{};
  final used = <int>[];
  int requests = 0;

  /// Whether this app can play what [other] sends now.
  bool hears(FakeApp other) =>
      theirs[(other.user, other.inUse!)] == other.own[other.inUse];

  Future<T> _asked<T>(T Function() answer) async {
    requests++;
    await Future<void>.delayed(world.delay());
    if (!world.arrives()) throw const TransportException('lost');
    final done = answer();
    await Future<void>.delayed(world.delay());
    if (!world.arrives()) throw const TransportException('lost on the way');
    return done;
  }

  void _check(String card) {
    final mine = world.holders[user];
    if (mine?.person.cardId == card) return;
    throw ConflictException(
      'not your card',
      code: mine == null ? CallRefusal.cardUnknown : CallRefusal.cardReplaced,
    );
  }

  @override
  Future<CallKeysState> putCard(Uint8List card) => _asked(() {
    final person = world.personFor(user, card);
    final before = world.holders[user]?.person.cardId;
    if (before != person.cardId) {
      world.sealed.removeWhere((ends, _) => ends.$1 == user || ends.$2 == user);
      world.holders[user] = _Holder(person);
      world.tell(
        world.holders.keys,
        CallCardAdded(person: person, replaces: before),
      );
    }
    return world.stateFor(user);
  });

  @override
  Future<CallKeysState> readKeys(String cardId) => _asked(() {
    _check(cardId);
    return world.stateFor(user);
  });

  @override
  Future<void> sendKeys(String cardId, int number, List<SealedCallKey> keys) =>
      _asked(() {
        _check(cardId);
        final me = world.holders[user]!;
        if (number < me.number) {
          throw const ConflictException('old', code: CallRefusal.keyIsOld);
        }
        if (number > me.number) {
          world.sealed.removeWhere((ends, _) => ends.$1 == user);
          me.number = number;
        }
        for (final key in keys) {
          for (final MapEntry(key: to, value: holder)
              in world.holders.entries) {
            if (holder.person.cardId != key.cardId) continue;
            world.boxes++;
            world.sealed[(user, to)] = key.sealed;
            world.tell(
              [to],
              CallKeySent(
                fromCard: cardId,
                toCard: key.cardId,
                number: number,
                sealed: key.sealed,
              ),
              isLasting: false,
            );
          }
        }
      });

  @override
  Future<void> wantKeys(String cardId, List<String> fromCards) => _asked(() {
    _check(cardId);
    final asked = world.holders.entries.where(
      (h) => fromCards.contains(h.value.person.cardId),
    );
    world.tell(
      asked.map((h) => h.key),
      CallKeyWanted(fromCard: cardId),
      isLasting: false,
    );
  });

  @override
  void useOwnKey(int slot, Uint8List key) {
    own[slot] = hexOf(key);
    inUse = slot;
    used.add(slot);
  }

  @override
  void clearOwnSlot(int slot, Uint8List noise) {
    if (slot == inUse) throw StateError('the slot in use was cleared');
    own[slot] = hexOf(noise);
  }

  @override
  void setKey(String userId, int slot, Uint8List key) =>
      theirs[(userId, slot)] = hexOf(key);

  @override
  void clearSlot(String userId, int slot, Uint8List noise) =>
      theirs[(userId, slot)] = hexOf(noise);
}

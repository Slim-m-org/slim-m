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

class Holder {
  Holder(this.person);

  final CallPerson person;
  int number = 0;

  Uint8List get card => person.card;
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
  final holders = <String, Holder>{};
  final sealed = <(String, String), Uint8List>{};

  /// Who is in the call by the server's knowledge: from a token or a heartbeat.
  final inCall = <String>{};

  /// Cards whose place a later one of the same member took.
  final replaced = <String>{};

  /// People a lying server puts into its lists.
  final lists = <CallPerson>[];

  /// By member, people a lying server shows to them alone, and people it hides from them.
  final showsOnly = <String, List<CallPerson>>{};
  final hides = <String, Set<String>>{};
  bool isComplete = true;
  bool losesEvents = false;
  Duration cardDelay = const Duration(milliseconds: 10);

  /// For cards that take their time, each app's in the order they were sent.
  Duration Function()? cardDelays;

  /// What the network does to a request or an event; false loses it.
  bool Function() arrives = () => true;
  Duration Function() delay = () => const Duration(milliseconds: 20);

  /// Every key message that passed the server.
  final passedOn = <CallKeySent>[];

  FakeApp app(
    int n, {
    bool Function(String)? mayBeHere,
    bool isSecondTry = false,
  }) {
    final app = FakeApp(this, userNamed(n), mayBeHere, isSecondTry);
    apps.add(app);
    inCall.add(app.user);
    return app;
  }

  FakeApp joins(int n) => app(n)..session.start();

  void pass(Duration time) => async.elapse(time);

  /// Every app's heartbeat, as every 15 seconds.
  void beat() {
    for (final app in apps.where((app) => app.end == null && !app.isGone)) {
      inCall.add(app.user);
      final mine = holders[app.user];
      final isKnown = mine?.person.cardId == app.session.cardId;
      app.session.onPulse(
        CallPulse(
          isKnown: isKnown,
          isReplaced: !isKnown && isReplaced(app.user, app.session.cardId),
          isComplete: isComplete,
          numbers: {
            if (isKnown)
              for (final h in holders.values) h.person.cardId: h.number,
          },
        ),
      );
    }
  }

  bool isReplaced(String user, String card) =>
      holders[user] != null || replaced.contains(card);

  void restart() {
    inCall.clear();
    replaced.clear();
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
    inCall.remove(user);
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
          isLasting ? app.untilNextCard() : delay(),
          () => app.session.onNews(callId, news),
        );
      }
    }
  }

  CallKeysState stateFor(String user) => CallKeysState(
    callId: callId,
    people: [
      for (final h in holders.values)
        if (!(hides[user]?.contains(h.person.userId) ?? false))
          CallPerson(
            userId: h.person.userId,
            cardId: h.person.cardId,
            card: h.person.card,
            vouch: h.person.vouch,
            number: h.number,
          ),
      ...lists,
      ...?showsOnly[user],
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
      place: mayBeHere == null
          ? CallPlace.channel(
              callId: callId,
              channelId: channelId,
              userId: user,
              serverKey: world.signer.publicKey,
              isSecondTry: again,
            )
          : CallPlace.conversation(
              callId: callId,
              channelId: channelId,
              userId: user,
              serverKey: world.signer.publicKey,
              mayBeHere: mayBeHere,
              isSecondTry: again,
            ),
      onEnd: (why) {
        end = why;
        keysAtEnd = {...own.values, ...theirs.values};
      },
      onKeptOut: keptOut.add,
      onChange: () => everDisagreed.addAll(session.disagreeing),
    );
  }

  final World world;
  final String user;
  late final CallKeySession session;
  CallKeyEnd? end;

  /// What lay in the slots when the media layer heard that the session was over.
  Set<String> keysAtEnd = {};

  /// Every real key that was ever put into a slot.
  final installed = <String>{};
  bool isGone = false;
  final keptOut = <String>[];

  /// This app's key slots, the slot in use, and what it holds of others.
  final own = <int, String>{};
  int? inUse;
  final theirs = <(String, int), String>{};
  final used = <int>[];
  int requests = 0;

  /// Its requests get lost, while news still reaches it.
  bool isCutOff = false;

  /// Its requests arrive, and the answers get lost.
  bool losesAnswers = false;

  /// Only the answers to its card get lost, so its first list is one it asks for later.
  bool losesCardAnswers = false;

  /// How many key messages it had for each receiving card.
  final sentTo = <String, int>{};

  /// Everybody this app ever showed as seeing other people.
  final everDisagreed = <String>{};
  Duration _lastCardAt = Duration.zero;

  Duration untilNextCard() {
    final now = world.async.elapsed;
    final at = now + (world.cardDelays?.call() ?? world.cardDelay);
    if (at > _lastCardAt) _lastCardAt = at;
    return _lastCardAt - now;
  }

  Uint8List cardOf(FakeApp other) => world.holders[other.user]!.card;

  /// Whether this app can play what [other] sends now.
  bool hears(FakeApp other) =>
      theirs[(other.user, other.inUse!)] == other.own[other.inUse];

  Future<T> _asked<T>(T Function() answer) async {
    requests++;
    await Future<void>.delayed(world.delay());
    if (isCutOff || !world.arrives()) throw const TransportException('lost');
    final T done;
    try {
      done = answer();
    } on ApiException {
      await Future<void>.delayed(world.delay());
      rethrow;
    }
    await Future<void>.delayed(world.delay());
    if (losesAnswers || !world.arrives()) {
      throw const TransportException('lost on the way');
    }
    return done;
  }

  void _check(String card) {
    final mine = world.holders[user];
    if (mine?.person.cardId == card) return;
    throw ConflictException(
      'not your card',
      code: world.isReplaced(user, card)
          ? CallRefusal.cardReplaced
          : CallRefusal.cardUnknown,
    );
  }

  @override
  Future<CallKeysState> putCard(Uint8List card) async {
    final state = await _putCard(card);
    if (losesCardAnswers) throw const TransportException('lost on the way');
    return state;
  }

  Future<CallKeysState> _putCard(Uint8List card) => _asked(() {
    if (!world.inCall.contains(user)) {
      throw const ForbiddenException(
        'join the call first',
        code: CallRefusal.notInCall,
      );
    }
    final person = world.personFor(user, card);
    if (world.replaced.contains(person.cardId)) {
      throw const ConflictException('gone', code: CallRefusal.cardReplaced);
    }
    final before = world.holders[user]?.person.cardId;
    if (before != person.cardId) {
      world.sealed.removeWhere((ends, _) => ends.$1 == user || ends.$2 == user);
      world.holders[user] = Holder(person);
      if (before != null) world.replaced.add(before);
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
            sentTo.update(key.cardId, (n) => n + 1, ifAbsent: () => 1);
            world.sealed[(user, to)] = key.sealed;
            final sent = CallKeySent(
              fromCard: cardId,
              toCard: key.cardId,
              number: number,
              sealed: key.sealed,
            );
            world.passedOn.add(sent);
            world.tell([to], sent, isLasting: false);
          }
        }
      });

  @override
  Future<CallKeysState> wantKeys(String cardId, List<String> fromCards) =>
      _asked(() {
        _check(cardId);
        final asked = world.holders.entries.where(
          (h) =>
              fromCards.contains(h.value.person.cardId) &&
              !world.sealed.containsKey((h.key, user)),
        );
        world.tell(
          asked.map((h) => h.key),
          CallKeyWanted(fromCard: cardId),
          isLasting: false,
        );
        return world.stateFor(user);
      });

  @override
  void useOwnKey(int slot, Uint8List key) {
    own[slot] = hexOf(key);
    installed.add(hexOf(key));
    inUse = slot;
    used.add(slot);
  }

  @override
  void clearOwnSlot(int slot, Uint8List noise) {
    if (slot == inUse && !session.isOver) {
      throw StateError('the slot in use was cleared');
    }
    own[slot] = hexOf(noise);
  }

  @override
  void setKey(String userId, int slot, Uint8List key) {
    installed.add(hexOf(key));
    theirs[(userId, slot)] = hexOf(key);
  }

  @override
  void clearSlot(String userId, int slot, Uint8List noise) =>
      theirs[(userId, slot)] = hexOf(noise);
}

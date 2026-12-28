// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A session against a server that forgets, withholds, repeats or makes things up
/// (docs/call-encryption.md, sections 6 and 13).
library;

import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_call_keys/call_keys.dart';
import 'package:slimm_call_keys/src/call_card.dart';
import 'package:slimm_call_keys/src/peer.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:test/test.dart';

import 'support_world.dart';

const _second = Duration(seconds: 1);

Future<void> main() async {
  final sodium = await SodiumSumoInit.init();
  final crypto = CallCrypto(sodium);

  void inWorld(void Function(World world) run) => fakeAsync((async) {
    final world = World(async, sodium, crypto);
    run(world);
    for (final app in world.apps) {
      app.session.dispose();
    }
    async.elapse(const Duration(minutes: 1));
    expect(async.pendingTimers, isEmpty, reason: 'nothing runs on');
  });

  /// Ann and Ben, twenty seconds into their call.
  (FakeApp, FakeApp) pair(World world) {
    final both = (world.joins(1), world.joins(2));
    world.pass(const Duration(seconds: 20));
    return both;
  }

  Uint8List sealed(World world, FakeApp from, FakeApp to) =>
      world.sealed[(from.user, to.user)]!;

  test('an app the server forgot waits for its heartbeat, then goes on', () {
    inWorld((world) {
      final (ann, ben) = pair(world);
      world.restart();
      // Before any heartbeat both have a new key to send, and are turned away.
      world.pass(const Duration(minutes: 10));
      expect((ann.end, ben.end), (null, null));
      expect(world.holders, isEmpty);
      world.beat();
      world.pass(const Duration(seconds: 3));
      expect(world.holders, hasLength(2));
      expect(ann.hears(ben) && ben.hears(ann), isTrue);
    });
  });

  test('a heartbeat that overtakes the refusal of a card is not lost', () {
    inWorld((world) {
      final ann = world.joins(1);
      world.pass(_second);
      world.restart();
      ann.session.catchUp();
      // The list is refused at 40 ms and the card at 60; the word on that is still on its way.
      world.pass(const Duration(milliseconds: 70));
      world.beat();
      world.pass(_second);
      expect(world.holders, hasLength(1));
    });
  });

  test('a phone the server gave up comes back with the card it had', () {
    inWorld((world) {
      final (ann, ben) = pair(world);
      final card = ben.session.cardId;
      world.leaves(ben.user);
      ben.session.catchUp();
      world.pass(const Duration(seconds: 5));
      expect(ben.end, isNull);
      expect(ben.hears(ann), isFalse);
      world.beat();
      world.pass(const Duration(seconds: 3));
      expect(ben.session.cardId, card);
      expect(ann.hears(ben) && ben.hears(ann), isTrue);
    });
  });

  test('however a session ends, no slot holds a key when it says so', () {
    inWorld((world) {
      final (ann, ben) = pair(world);
      // A key lies ready and an old one is not cleared yet.
      world.joins(3);
      world.pass(const Duration(milliseconds: 1500));
      expect(ann.own.length, greaterThan(1));
      world.joins(1);
      world.pass(_second);
      expect(ann.end, CallKeyEnd.replaced);
      expect(ann.keysAtEnd, isNotEmpty);
      expect(ann.keysAtEnd.intersection(ann.installed), isEmpty);

      ben.session.dispose();
      final left = {...ben.own.values, ...ben.theirs.values};
      expect(left.intersection(ben.installed), isEmpty);
    });
  });

  test('a false goodbye does not make an old key good again', () {
    inWorld((world) {
      final (ann, ben) = pair(world);
      final first = sealed(world, ben, ann);
      world.pass(const Duration(minutes: 10, seconds: 5));
      final second = sealed(world, ben, ann);
      expect(second, isNot(first));
      final person = world.personFor(ben.user, ann.cardOf(ben));
      final news = ann.session.onNews;
      news(callId, CallCardGone(userId: ben.user, cardId: person.cardId));
      news(callId, CallCardAdded(person: person));
      CallKeySent sent(int number, Uint8List box) => CallKeySent(
        fromCard: person.cardId,
        toCard: ann.session.cardId,
        number: number,
        sealed: box,
      );
      news(callId, sent(1, first));
      expect(ann.session.members.single.isHeard, isFalse);
      expect(ann.hears(ben), isFalse);
      news(callId, sent(2, second));
      expect(ann.hears(ben), isTrue, reason: 'the newest is still good');
    });
  });

  test('another key under a number that was used is refused after all', () {
    inWorld((world) {
      final ann = world.joins(1);
      world.pass(_second);
      final pair = crypto.newPair();
      final card = CallCard(
        call: uuidBytes(callId),
        channel: uuidBytes(channelId),
        subject: uuidBytes(userNamed(2)),
        app: 1,
        boxPublic: pair.public,
      ).encode();
      final person = world.personFor(userNamed(2), card);
      void comesWith(int filler) {
        ann.session.onNews(callId, CallCardAdded(person: person));
        ann.session.onNews(
          callId,
          CallKeySent(
            fromCard: person.cardId,
            toCard: ann.session.cardId,
            number: 5,
            sealed: crypto.sealKey(
              from: card,
              to: world.holders[ann.user]!.card,
              fromSecret: pair.secret,
              order: 1,
              number: 5,
              secret: Uint8List(32)..fillRange(0, 32, filler),
              list: Uint8List(32),
            ),
          ),
        );
      }

      comesWith(1);
      expect(ann.session.members.single.isHeard, isTrue);
      ann.session.onNews(
        callId,
        CallCardGone(userId: person.userId, cardId: person.cardId),
      );
      comesWith(2);
      expect(ann.session.members.single.isHeard, isFalse);
      pair.dispose();
    });
  });

  test('who asks for a key without end gets it once in two seconds', () {
    inWorld((world) {
      final (ann, ben) = pair(world);
      final before = ann.requests;
      for (var i = 0; i < 200; i++) {
        ann.session.onNews(callId, CallKeyWanted(fromCard: ben.session.cardId));
        world.pass(const Duration(milliseconds: 50));
      }
      expect(ann.requests - before, inInclusiveRange(5, 7));
    });
  });

  test('a new key that is held back shows after eleven minutes', () {
    inWorld((world) {
      final (ann, _) = pair(world);
      bool isStuck() => ann.session.members.single.isStuck;
      world.pass(const Duration(minutes: 25));
      expect(isStuck(), isFalse, reason: 'keys came');

      world.arrives = () => false;
      world.pass(const Duration(minutes: 5));
      expect(isStuck(), isFalse);
      world.pass(const Duration(minutes: 2));
      expect(isStuck(), isTrue);
      expect(ann.session.members.single.isHeard, isFalse);
      world.arrives = () => true;
      world.pass(const Duration(minutes: 1));
      expect(isStuck(), isFalse, reason: 'it came after all');
    });
  });

  test('a frame under a key that never came is asked about, an old not', () {
    inWorld((world) {
      final (ann, ben) = pair(world);
      world.pass(const Duration(minutes: 21));
      final inUse = ben.inUse!;
      ann.session.onFrameWithoutKey(ben.user, inUse - 1);
      expect(ann.session.members.single.isHeard, isTrue, reason: 'a late one');
      ann.session.onFrameWithoutKey(ben.user, inUse);
      expect(ann.session.members.single.isHeard, isTrue);
      final before = ann.requests;
      ann.session.onFrameWithoutKey(ben.user, inUse + 1);
      expect(ann.session.members.single.isHeard, isFalse);
      world.pass(const Duration(seconds: 2));
      expect(ann.requests, greaterThan(before));
    });
  });

  test('who left stays shown until a key they do not have is in use', () {
    inWorld((world) {
      final (ann, ben) = pair(world);
      final eve = world.joins(3);
      world.pass(const Duration(seconds: 20));
      // A newcomer makes a key that eve still gets; she leaves before it is used.
      world.joins(4);
      world.pass(const Duration(milliseconds: 300));
      world.leaves(eve.user);
      final seen = <bool>{};
      for (var i = 0; i < 60; i++) {
        world.pass(const Duration(milliseconds: 50));
        if (ann.session.members.any((m) => m.userId == eve.user)) continue;
        final canHear = eve.hears(ann);
        seen.add(canHear);
        if (canHear) expect(ann.session.leaving, {eve.user});
      }
      expect(seen, {true, false});
      expect(ann.session.leaving, isEmpty);
      expect(ben.session.leaving, isEmpty);
    });
  });

  test('a late list does not bring a replaced card back', () {
    inWorld((world) {
      final (ann, ben) = pair(world);
      final old = ben.session.cardId;
      ann.session.catchUp();
      // The answer with the old card is on its way when the new one is announced.
      world.pass(const Duration(milliseconds: 25));
      final card = CallCard(
        call: uuidBytes(callId),
        channel: uuidBytes(channelId),
        subject: uuidBytes(ben.user),
        app: 1,
        boxPublic: crypto.newPair().public,
      ).encode();
      ann.session.onNews(
        callId,
        CallCardAdded(person: world.personFor(ben.user, card), replaces: old),
      );
      world.pass(const Duration(milliseconds: 40));
      final cards = ann.session.members.map((m) => m.cardId);
      expect(cards, [hexOf(cardIdOf(card))]);
    });
  });

  test('a member written another way is not a second person', () {
    inWorld((world) {
      const small = 'abcdefab-0000-4000-8000-00000000000a';
      final ann = world.joins(1);
      world.pass(_second);
      for (final written in [
        small.toUpperCase(),
        small.replaceAll('-', ''),
        '',
      ]) {
        final card = CallCard(
          call: uuidBytes(callId),
          channel: uuidBytes(channelId),
          subject: uuidBytes(small),
          app: 1,
          boxPublic: crypto.newPair().public,
        ).encode();
        final person = world.personFor(written, card);
        ann.session.onNews(callId, CallCardAdded(person: person));
        expect(ann.session.refused[written], 'subject');
      }
      expect(ann.session.members, isEmpty);
    });
  });

  test('who is no member of the conversation any more gets no new key', () {
    inWorld((world) {
      final members = {userNamed(1), userNamed(2)};
      final ann = world.app(1, mayBeHere: members.contains)..session.start();
      final (ben, eve) = (world.joins(2), world.joins(3));
      world.pass(const Duration(seconds: 20));
      expect(ann.session.refused, {eve.user: 'stranger'});

      members
        ..remove(ben.user)
        ..add(eve.user);
      ann.session.membersChanged();
      world.pass(const Duration(seconds: 4));
      expect(ann.session.members.single.userId, eve.user);
      expect(ann.session.refused, {ben.user: 'stranger'});
      expect(ben.hears(ann), isFalse);
      expect(eve.hears(ann), isTrue);
    });
  });

  test('a list with another card of the own account ends the session', () {
    inWorld((world) {
      final (ann, _) = pair(world);
      ann.isGone = true;
      final phone = world.app(1);
      final card = CallCard(
        call: uuidBytes(callId),
        channel: uuidBytes(channelId),
        subject: uuidBytes(ann.user),
        app: 1,
        boxPublic: crypto.newPair().public,
      ).encode();
      world.lists.add(world.personFor(phone.user, card));
      ann.session.catchUp();
      world.pass(_second);
      expect(ann.end, CallKeyEnd.replaced);
    });
  });

  test('old slots are cleared although new keys keep coming', () {
    fakeAsync((async) {
      final card = Uint8List(cardBytes);
      final person = CallPerson(
        userId: userNamed(1),
        cardId: hexOf(cardIdOf(card)),
        card: card,
        vouch: Uint8List(64),
      );
      final peer = Peer(person, 0, onOverdue: () {});
      final held = <int>{};
      for (var number = 1; number <= 5; number++) {
        peer.take(
          number,
          crypto.random(32),
          crypto,
          install: (slot, _) => held.add(slot),
          clear: (slot, _) => held.remove(slot),
        );
        async.elapse(const Duration(seconds: 5));
      }
      // The third came fifteen seconds ago, so nothing before it is needed.
      expect(held, {3, 4, 5});
      peer.dispose();
    });
  });
}

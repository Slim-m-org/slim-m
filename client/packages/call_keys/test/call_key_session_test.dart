// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who can hear whom, through joins, departures, losses, restarts and a server that lies
/// (docs/call-encryption.md, section 6).
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_call_keys/call_keys.dart';
import 'package:slimm_call_keys/src/call_card.dart';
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
    expect(async.pendingTimers.where((t) => t.isPeriodic), isEmpty);
  });

  void everybodyHears(Iterable<FakeApp> apps) {
    for (final a in apps) {
      for (final b in apps.where((b) => b != a)) {
        expect(a.hears(b), isTrue, reason: '${a.user} hears ${b.user}');
      }
    }
  }

  CallCard forged(FakeApp about, {int role = 1, String? subject}) => CallCard(
    call: uuidBytes(callId),
    channel: uuidBytes(channelId),
    subject: uuidBytes(subject ?? about.user),
    role: role,
    app: role == 1 ? 1 : 3,
    boxPublic: crypto.newPair().public,
  );

  test('the own key is in place before anything is asked of the server', () {
    inWorld((world) {
      final ann = world.joins(1);
      expect(ann.inUse, 1);
      expect(ann.own[1], hasLength(64));
    });
  });

  test('two people hear each other, and each has a key of their own', () {
    inWorld((world) {
      final (ann, ben) = (world.joins(1), world.joins(2));
      world.pass(_second);
      everybodyHears([ann, ben]);
      expect(ann.own[ann.inUse], isNot(ben.own[ben.inUse]));
      expect(ann.session.wordCards.map(hexOf).toSet(), {
        ann.session.cardId,
        ben.session.cardId,
      });
      expect(
        ann.session.wordCards.map(hexOf).toSet(),
        ben.session.wordCards.map(hexOf).toSet(),
      );
    });
  });

  test('a newcomer never gets a key that is older than ten seconds', () {
    inWorld((world) {
      final (ann, ben) = (world.joins(1), world.joins(2));
      world.pass(const Duration(minutes: 3));
      final before = ann.own[ann.inUse];
      final eve = world.joins(3);
      world.pass(const Duration(seconds: 2));
      everybodyHears([ann, ben, eve]);
      expect(ann.own[ann.inUse], isNot(before));
      expect(eve.theirs.values, isNot(contains(before)));

      final current = ann.inUse;
      final dan = world.joins(4);
      world.pass(const Duration(seconds: 2));
      expect(ann.inUse, current, reason: 'a second one within ten seconds');
      everybodyHears([ann, ben, eve, dan]);
    });
  });

  test('who left cannot open what is said two seconds later', () {
    inWorld((world) {
      final apps = [for (var n = 1; n <= 3; n++) world.joins(n)];
      final [ann, ben, eve] = apps;
      world.pass(const Duration(seconds: 20));
      world.leaves(eve.user);
      world.pass(const Duration(milliseconds: 100));
      expect(ann.session.leaving, {eve.user});
      expect(ann.hears(eve), isFalse, reason: 'her slots go at once');
      expect(eve.hears(ann), isTrue, reason: 'not yet changed');
      world.pass(const Duration(milliseconds: 2300));
      expect(eve.hears(ann), isFalse);
      expect(eve.hears(ben), isFalse);
      expect(ann.session.leaving, isEmpty);
      everybodyHears([ann, ben]);
    });
  });

  test('a key is changed even when the server will not pass it on', () {
    inWorld((world) {
      final [ann, ben, eve] = [for (var n = 1; n <= 3; n++) world.joins(n)];
      world.pass(const Duration(seconds: 20));
      world.leaves(eve.user);
      world.pass(const Duration(milliseconds: 50));
      world.arrives = () => false;
      world.pass(const Duration(seconds: 7));
      expect(eve.hears(ann), isFalse);
      world.arrives = () => true;
      world.pass(const Duration(seconds: 40));
      everybodyHears([ann, ben]);
    });
  });

  test('several departures within a second are one change', () {
    inWorld((world) {
      final apps = [for (var n = 1; n <= 6; n++) world.joins(n)];
      world.pass(const Duration(seconds: 20));
      final before = apps.first.used.length;
      for (final app in apps.skip(3)) {
        world.leaves(app.user);
        world.pass(const Duration(milliseconds: 200));
      }
      world.pass(const Duration(seconds: 4));
      expect(apps.first.used.length, before + 1);
      everybodyHears(apps.take(3));
    });
  });

  test('keys change every ten minutes, and old slots are overwritten', () {
    inWorld((world) {
      final (ann, ben) = (world.joins(1), world.joins(2));
      world.pass(_second);
      final first = ann.own[1]!;
      for (var i = 0; i < 18; i++) {
        final before = ann.own[ann.inUse];
        world.pass(const Duration(minutes: 10));
        world.pass(const Duration(seconds: 3));
        everybodyHears([ann, ben]);
        world.pass(const Duration(seconds: 12));
        expect(ann.own.values, isNot(contains(before)));
        expect(ben.theirs.values, isNot(contains(before)));
      }
      expect(ann.used.length, greaterThan(16));
      expect(ann.own.values, isNot(contains(first)));
      expect(ben.theirs.values, isNot(contains(first)));
      final live = ann.own[ann.inUse];
      final held = ben.theirs.entries.where((e) => e.key.$1 == ann.user);
      expect(
        held.where((e) => ann.own[e.key.$2] == e.value).map((e) => e.value),
        [live],
        reason: 'only the key in use is left',
      );
    });
  });

  for (final isKept in [true, false]) {
    final whose = isKept ? 'the server' : 'its sender';
    test('a lost key message is found by its number and got from $whose', () {
      inWorld((world) {
        final [ann, ben, eve] = [for (var n = 1; n <= 3; n++) world.joins(n)];
        world.pass(const Duration(seconds: 20));
        // The requests of the next change arrive, its passing events do not.
        world.losesEvents = true;
        eve.isGone = true;
        world.leaves(eve.user);
        world.pass(const Duration(seconds: 3));
        world.losesEvents = false;
        if (!isKept) world.sealed.clear();
        world.pass(const Duration(seconds: 3));
        expect(ben.hears(ann), isFalse, reason: 'nothing told him yet');
        world.beat();
        world.pass(const Duration(seconds: 2));
        everybodyHears([ann, ben]);
      });
    });
  }

  test('a key that overtakes its card waits for it', () {
    inWorld((world) {
      final ann = world.joins(1);
      world.pass(const Duration(seconds: 2));
      world.cardDelay = const Duration(milliseconds: 500);
      final ben = world.joins(2);
      world.pass(const Duration(milliseconds: 520));
      expect(ann.hears(ben), isTrue);
    });
  });

  test('a list that was on its way when somebody left brings nobody back', () {
    inWorld((world) {
      final [ann, ben, eve] = [for (var n = 1; n <= 3; n++) world.joins(n)];
      world.pass(const Duration(seconds: 20));
      ann.session.catchUp();
      world.pass(const Duration(milliseconds: 25));
      world.leaves(eve.user);
      world.pass(const Duration(milliseconds: 40));
      expect(ann.session.members.map((m) => m.userId), [ben.user]);
      world.pass(const Duration(seconds: 4));
      expect(eve.hears(ann), isFalse);
      expect(ann.session.members, hasLength(1));
    });
  });

  test('after a restart of the server everybody comes back as they were', () {
    inWorld((world) {
      final apps = [for (var n = 1; n <= 4; n++) world.joins(n)];
      world.pass(const Duration(seconds: 30));
      final cards = [for (final app in apps) app.session.cardId];
      world.restart();
      world.beat();
      world.pass(const Duration(seconds: 5));
      expect([for (final app in apps) app.session.cardId], cards);
      expect(world.holders, hasLength(4));
      expect(world.sealed, hasLength(12), reason: 'kept for newcomers again');
      for (final app in apps) {
        expect(app.session.members, hasLength(3), reason: 'nobody was dropped');
      }
      everybodyHears(apps);
      final late = world.joins(9);
      world.pass(const Duration(seconds: 3));
      everybodyHears([...apps, late]);
    });
  });

  test('somebody missing from a complete list has left, from another not', () {
    inWorld((world) {
      final (ann, ben) = (world.joins(1), world.joins(2));
      world.pass(const Duration(seconds: 15));
      world.holders.remove(ben.user);
      ben.isGone = true;
      world.isComplete = false;
      world.beat();
      world.pass(_second);
      expect(ann.session.members, hasLength(1));
      world.isComplete = true;
      world.beat();
      world.pass(_second);
      expect(ann.session.members, isEmpty);
    });
  });

  test('a second device takes over and the first never comes back', () {
    inWorld((world) {
      final (ann, ben) = (world.joins(1), world.joins(2));
      world.pass(const Duration(seconds: 15));
      final phone = world.joins(1);
      world.pass(const Duration(seconds: 4));
      expect(ann.end, CallKeyEnd.replaced);
      final asked = ann.requests;
      everybodyHears([phone, ben]);
      expect(ann.hears(ben), isFalse, reason: 'the old device is out');
      world.pass(const Duration(minutes: 1));
      expect(ann.requests, asked);
      expect(ben.session.members, hasLength(1));
    });
  });

  test('a first device that missed the news stops at its next heartbeat', () {
    inWorld((world) {
      final ann = world.joins(1);
      world.pass(_second);
      ann.isGone = true;
      world.joins(1);
      world.pass(_second);
      ann.isGone = false;
      world.beat();
      expect(ann.end, CallKeyEnd.replaced);
    });
  });

  test('a card that fails a check gets no key and is named', () {
    inWorld((world) {
      final (ann, ben) = (world.joins(1), world.joins(2));
      world.pass(_second);
      final sent = world.passedOn.length;
      void says(CallPerson person) =>
          ann.session.onNews(callId, CallCardAdded(person: person));

      final unvouched = forged(ben, subject: userNamed(7)).encode();
      says(
        CallPerson(
          userId: userNamed(7),
          cardId: hexOf(cardIdOf(unvouched)),
          card: unvouched,
          vouch: Uint8List(64),
        ),
      );
      expect(ann.session.refused[userNamed(7)], 'vouch');
      final bot = forged(ben, role: 2, subject: userNamed(8)).encode();
      says(world.personFor(userNamed(8), bot));
      expect(ann.session.refused[userNamed(8)], 'role');
      final other = forged(ben, subject: userNamed(9)).encode();
      says(world.personFor(userNamed(10), other));
      expect(ann.session.refused[userNamed(10)], 'subject');
      world.pass(const Duration(seconds: 5));
      expect(ann.session.members, hasLength(1));
      expect(world.passedOn.length, sent);
    });
  });

  test('a stranger the server puts into a direct call gets no key', () {
    inWorld((world) {
      final ann = world.app(1, mayBeHere: (user) => user == userNamed(2))
        ..session.start();
      final ben = world.joins(2);
      world.pass(_second);
      final eve = world.joins(3);
      world.pass(const Duration(seconds: 3));
      expect(ann.hears(ben), isTrue);
      expect(eve.hears(ann), isFalse);
      expect(ann.session.refused, {eve.user: 'stranger'});
    });
  });

  test('when nobody can be heard the app joins again once, then says so', () {
    inWorld((world) {
      final mute = forged(world.app(8), subject: userNamed(5)).encode();
      world.restart();
      world.isComplete = true;
      for (final again in [false, true]) {
        final ann = world.app(again ? 2 : 1, isSecondTry: again);
        ann.session.start();
        world.pass(_second);
        final person = world.personFor(userNamed(5), mute);
        ann.session.onNews(callId, CallCardAdded(person: person));
        world.isComplete = false;
        world.pass(const Duration(seconds: 6));
        expect(ann.session.members.every((m) => m.isStuck), isTrue);
        world.pass(const Duration(seconds: 6));
        expect(ann.end, again ? isNull : CallKeyEnd.nobodyHeard);
        expect(ann.session.isDeaf, again);
      }
    });
  });

  test('news of another call changes nothing', () {
    inWorld((world) {
      final (ann, ben) = (world.joins(1), world.joins(2));
      world.pass(_second);
      ann.session.onNews(
        channelId,
        CallCardGone(userId: ben.user, cardId: ben.session.cardId),
      );
      expect(ann.session.members, hasLength(1));
    });
  });

  test('somebody whose app cannot encrypt is told of', () {
    inWorld((world) {
      final ann = world.joins(1);
      ann.session.onNews(callId, CallKeptOut(userId: userNamed(2)));
      expect(ann.keptOut, [userNamed(2)]);
    });
  });

  test(
    tags: 'slow',
    'fifty people on a bad network all hear each other in the end',
    () {
      inWorld((world) {
        final luck = Random(20261227);
        world.arrives = () => luck.nextInt(100) >= 10;
        world.delay = () => Duration(milliseconds: luck.nextInt(400));
        final apps = <FakeApp>[];
        for (var n = 1; n <= 50; n++) {
          apps.add(world.joins(n));
          world.pass(Duration(milliseconds: luck.nextInt(300)));
        }
        void minutes(int count) {
          for (var i = 0; i < count * 4; i++) {
            world.pass(const Duration(seconds: 15));
            world.beat();
          }
          world.pass(const Duration(seconds: 5));
        }

        minutes(3);
        final running = apps.where((app) => app.end == null).toList();
        expect(
          running.length,
          greaterThan(45),
          reason: 'few had to join again',
        );
        everybodyHears(running);
        for (final app in running.take(10).toList()) {
          app
            ..isGone = true
            ..session.dispose();
          world.leaves(app.user);
        }
        minutes(3);
        everybodyHears(running.skip(10));
      });
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

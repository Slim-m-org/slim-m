// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether everybody sees the same people (docs/call-encryption.md, section 6, "One list for
/// everybody"): a difference that a server makes is shown, one that a bad network makes is not.
library;

import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_call_keys/call_keys.dart';
import 'package:slimm_call_keys/src/call_card.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:test/test.dart';

import 'support_world.dart';

/// Set with `-D` to try other storms than the one that always runs.
const seed = int.fromEnvironment('SEED', defaultValue: 20261227);
const loss = int.fromEnvironment('LOSS', defaultValue: 20);
const delay = int.fromEnvironment('DELAY', defaultValue: 1000);
const storm = int.fromEnvironment('STORM', defaultValue: 45);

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

  void seconds(World world, int count) => world.pass(Duration(seconds: count));

  /// Four people, long enough together that nobody is new to anybody.
  List<FakeApp> four(World world) {
    final apps = [for (var n = 1; n <= 4; n++) world.joins(n)];
    seconds(world, 40);
    return apps;
  }

  CallPerson invented(World world, int n) {
    final pair = crypto.newPair();
    final card = CallCard(
      call: uuidBytes(callId),
      channel: uuidBytes(channelId),
      subject: uuidBytes(userNamed(n)),
      app: 1,
      boxPublic: pair.public,
    ).encode();
    pair.dispose();
    return world.personFor(userNamed(n), card);
  }

  void showTo(World world, FakeApp app, CallPerson person) {
    world.showsOnly.putIfAbsent(app.user, () => []).add(person);
    world.tell([app.user], CallCardAdded(person: person));
  }

  void takeFrom(World world, FakeApp app, CallPerson person) {
    world.showsOnly.remove(app.user);
    app.session.onNews(
      callId,
      CallCardGone(userId: person.userId, cardId: person.cardId),
    );
  }

  Set<String> usersOf(Iterable<FakeApp> apps) => {
    for (final app in apps) app.user,
  };

  void nobodyDisagreed(Iterable<FakeApp> apps) {
    for (final app in apps) {
      expect(app.everDisagreed, isEmpty, reason: '${app.user} showed it');
    }
  }

  for (final wait in [0, 1, 5, 9]) {
    test('a member that one person alone is shown is noticed by everybody, '
        '$wait seconds after a new key', () {
      inWorld((world) {
        final apps = four(world);
        final ann = apps.first;
        final others = apps.skip(1).toList();
        apps.add(world.joins(5));
        others.add(apps.last);
        seconds(world, wait);
        final madeUp = invented(world, 99);
        showTo(world, ann, madeUp);
        seconds(world, 9);
        nobodyDisagreed(apps);
        seconds(world, 21);
        expect(ann.session.disagreeing, usersOf(others));
        for (final other in others) {
          expect(other.session.disagreeing, {ann.user});
          expect(ann.hears(other) && other.hears(ann), isTrue);
        }

        world.showsOnly.clear();
        world.tell([
          ann.user,
        ], CallCardGone(userId: madeUp.userId, cardId: madeUp.cardId));
        seconds(world, 14);
        for (final app in apps) {
          expect(app.session.disagreeing, isEmpty);
        }
      });
    });
  }

  test('a member hidden from one person is noticed by everybody', () {
    inWorld((world) {
      final apps = four(world);
      final [ann, _, _, dan] = apps;
      world.hides[ann.user] = {dan.user};
      ann.session.onNews(
        callId,
        CallCardGone(userId: dan.user, cardId: dan.session.cardId),
      );
      seconds(world, 30);
      expect(ann.session.disagreeing, usersOf(apps.sublist(1, 3)));
      expect(apps[1].session.disagreeing, {ann.user});
      world.beat();
      seconds(world, 6);
      // She sends him nothing any more, so he does not hear her at all.
      final hers = dan.session.members.singleWhere((m) => m.userId == ann.user);
      expect(hers.isStuck, isTrue);
    });
  });

  for (final (turn, isComplete) in [(8, true), (20, true), (50, false)]) {
    test('a made-up member who is out for an instant every $turn seconds is '
        'noticed', () {
      inWorld((world) {
        final apps = four(world);
        final ann = apps.first;
        world.isComplete = isComplete;
        final madeUp = invented(world, 99);
        int? shownAt;
        showTo(world, ann, madeUp);
        for (var second = 1; second <= 600; second++) {
          seconds(world, 1);
          if (second % 15 == 0) world.beat();
          final isShown = ann.session.disagreeing.length == 3;
          if (isShown) shownAt ??= second;
          if (shownAt != null) {
            expect(isShown, isTrue, reason: 'and it stays, at $second');
          }
          if (second % turn != 0) continue;
          takeFrom(world, ann, madeUp);
          showTo(world, ann, madeUp);
        }
        expect(shownAt, lessThan(75));
        for (final other in apps.skip(1)) {
          expect(other.everDisagreed, {ann.user});
        }
      });
    });
  }

  for (final turn in [9, 14, 20, 50]) {
    for (final pause in [50, 2000, 4000, 6000]) {
      for (final isComplete in [true, false]) {
        test('one with a new card every $turn s, $pause ms apart, is noticed '
            'by a list that is ${isComplete ? '' : 'not '}complete', () {
          inWorld((world) {
            final ann = four(world).first;
            world.isComplete = isComplete;
            final begin = world.async.elapsed;
            Duration? shownAfter;
            while (shownAfter == null &&
                world.async.elapsed - begin < const Duration(minutes: 10)) {
              final madeUp = invented(world, 99);
              showTo(world, ann, madeUp);
              for (var second = 1; second <= turn; second++) {
                seconds(world, 1);
                if (ann.session.disagreeing.length == 3) {
                  shownAfter ??= world.async.elapsed - begin;
                }
              }
              takeFrom(world, ann, madeUp);
              world
                ..pass(Duration(milliseconds: pause))
                ..beat();
            }
            printOnFailure('shown after $shownAfter');
            expect(shownAfter, lessThan(const Duration(seconds: 240)));
          });
        });
      }
    }
  }

  test('older messages, handed out again or late, change nothing', () {
    inWorld((world) {
      final apps = four(world);
      final [ann, ben, ...] = apps;
      final before = world.passedOn.lastWhere(
        (key) =>
            key.fromCard == ann.session.cardId &&
            key.toCard == ben.session.cardId,
      );
      showTo(world, ann, invented(world, 99));
      seconds(world, 30);
      expect(ben.session.disagreeing, {ann.user});
      ben.session.onNews(callId, before);
      seconds(world, 12);
      expect(ben.session.disagreeing, {ann.user});
    });
    inWorld((world) {
      final [ann, ben, ...] = four(world);
      world.joins(5);
      seconds(world, 20);
      final toBen = world.passedOn.where(
        (key) =>
            key.fromCard == ann.session.cardId &&
            key.toCard == ben.session.cardId,
      );
      for (final key in toBen.toList()) {
        ben.session.onNews(callId, key);
      }
      seconds(world, 70);
      expect(ben.everDisagreed, isEmpty);
    });
  });

  test('a server that passes no newer list on is noticed within a minute', () {
    inWorld((world) {
      final apps = four(world);
      final ann = apps.first;
      world.losesEvents = true;
      showTo(world, ann, invented(world, 99));
      seconds(world, 1);
      world.sealed.clear();
      seconds(world, 61);
      expect(ann.session.disagreeing, usersOf(apps.skip(1)));
    });
  });

  test(
    'one who is there for 59 seconds at a time is noticed although the server '
    'hands key messages out only when asked',
    () {
      inWorld((world) {
        final ann = four(world).first;
        world.losesEvents = true;
        for (var turn = 0; turn < 5; turn++) {
          final madeUp = invented(world, 99);
          showTo(world, ann, madeUp);
          for (var second = 1; second <= 369; second++) {
            seconds(world, 1);
            if (second % 15 == 0) world.beat();
            if (second == 59) takeFrom(world, ann, madeUp);
          }
        }
        expect(ann.everDisagreed, isNotEmpty);
      });
    },
  );

  test('others who come and go all the time do not hide it for long', () {
    inWorld((world) {
      final apps = four(world);
      final ann = apps.first;
      showTo(world, ann, invented(world, 99));
      for (var n = 10; n < 18; n++) {
        final guest = world.joins(n);
        seconds(world, 4);
        guest
          ..isGone = true
          ..session.dispose();
        world.leaves(guest.user);
        seconds(world, 4);
      }
      expect(ann.session.disagreeing, usersOf(apps.skip(1)));
    });
  });

  test('a server that answers no question is noticed within a minute', () {
    inWorld((world) {
      final apps = four(world);
      world.isComplete = false;
      showTo(world, apps.first, invented(world, 99));
      seconds(world, 15);
      nobodyDisagreed(apps);
      world.arrives = () => false;
      seconds(world, 47);
      expect(apps.first.session.disagreeing, usersOf(apps.skip(1)));
    });
  });

  test('a phone without a connection for half a minute is no difference', () {
    inWorld((world) {
      final apps = four(world);
      final ben = apps[1]..isGone = true;
      apps.add(world.joins(5));
      seconds(world, 30);
      ben
        ..isGone = false
        ..session.catchUp();
      seconds(world, 60);
      nobodyDisagreed(apps);
      expect(ben.hears(apps.last), isTrue);
    });
  });

  test('a server that starts again while somebody joins makes none either', () {
    inWorld((world) {
      final apps = four(world);
      world.restart();
      apps.add(world.joins(5));
      seconds(world, 14);
      world.beat();
      seconds(world, 46);
      world.isComplete = true;
      world.beat();
      seconds(world, 60);
      nobodyDisagreed(apps);
    });
  });

  test('who hears of a newer list but gets no answer waits for one', () {
    inWorld((world) {
      final apps = four(world);
      final ann = apps.first..isGone = true;
      apps.add(world.joins(5));
      // Only the card passes her by.
      world.pass(const Duration(milliseconds: 25));
      ann
        ..isGone = false
        ..isCutOff = true;
      seconds(world, 40);
      nobodyDisagreed([ann]);
      ann.isCutOff = false;
      seconds(world, 15);
      nobodyDisagreed([ann]);
      expect(ann.session.members, hasLength(4));
    });
  });

  test(
    'who never got the list does not tell the few they know as everybody',
    () {
      inWorld((world) {
        final apps = four(world);
        final eve = world.joins(5)..losesAnswers = true;
        apps.add(eve);
        seconds(world, 1);
        apps.add(world.joins(6));
        seconds(world, 30);
        nobodyDisagreed(apps);
        eve.losesAnswers = false;
        seconds(world, 40);
        nobodyDisagreed(apps);
        for (final other in apps.where((app) => app != eve)) {
          expect(other.hears(eve) && eve.hears(other), isTrue);
        }
      });
    },
  );

  test(
    'who gets the list only by asking still sends to whoever came before',
    () {
      inWorld((world) {
        final apps = four(world);
        final eve = world.joins(5)..losesCardAnswers = true;
        seconds(world, 1);
        apps.add(world.joins(6));
        // From here on nobody can ask her for it.
        world.losesEvents = true;
        seconds(world, 15);
        for (final other in apps) {
          expect(other.hears(eve), isTrue, reason: '${other.user} hears her');
        }
      });
    },
  );

  test('a message the server kept is not the same said again', () {
    inWorld((world) {
      final [ann, ben, ...] = four(world);
      world.losesEvents = true;
      ben.isCutOff = true;
      final guest = world.joins(5);
      seconds(world, 3);
      guest
        ..isGone = true
        ..session.dispose();
      world.leaves(guest.user);
      seconds(world, 3);
      ann.isCutOff = true;
      world.joins(6);
      seconds(world, 9);
      ben.isCutOff = false;
      seconds(world, 16);
      nobodyDisagreed([ben]);
      ann.isCutOff = false;
      seconds(world, 40);
      nobodyDisagreed([ben]);
    });
  });

  test('a list without a new key goes out at most once in ten seconds', () {
    inWorld((world) {
      final apps = four(world);
      final [ann, ben, ...] = apps;
      int sent() => ann.sentTo[ben.session.cardId]!;
      final before = sent();
      apps.add(world.joins(5));
      seconds(world, 1);
      expect(sent() - before, 1, reason: 'a new key, which has the list');
      for (var n = 6; n <= 8; n++) {
        apps.add(world.joins(n));
        seconds(world, 3);
      }
      expect(sent() - before, 2);
      seconds(world, 30);
      expect(sent() - before, 3, reason: 'the last one, and then silence');
      nobodyDisagreed(apps);
    });
  });

  test(
    tags: 'slow',
    'fifty people who come and go on a bad network never see a difference',
    () {
      inWorld((world) {
        final luck = Random(seed + loss);
        world.arrives = () => luck.nextInt(100) >= loss;
        Duration someTime() => Duration(milliseconds: luck.nextInt(delay));
        world.delay = someTime;
        world.cardDelays = someTime;
        final apps = <int, FakeApp>{};
        void goes(int n) {
          final app = apps.remove(n)!
            ..isGone = true
            ..session.dispose();
          world.leaves(app.user);
        }

        for (var n = 1; n <= 50; n++) {
          apps[n] = world.joins(n);
          world.pass(Duration(milliseconds: luck.nextInt(300)));
        }
        var changes = 0;
        for (var second = 1; second <= storm + 100; second++) {
          seconds(world, 1);
          if (second % 15 == 0) world.beat();
          for (final MapEntry(key: n, value: app) in {...apps}.entries) {
            if (app.end != null) goes(n);
          }
          // Sometimes many at once, and then quiet.
          if (second > storm) continue;
          final many = luck.nextInt(60) == 0 ? 15 : luck.nextInt(2);
          for (var i = 0; i < many; i++) {
            final n = 1 + luck.nextInt(50);
            changes++;
            apps.containsKey(n) ? goes(n) : apps[n] = world.joins(n);
          }
        }
        expect(changes, greaterThan(storm / 3));
        nobodyDisagreed(world.apps);

        final ann = apps.values.first;
        showTo(world, ann, invented(world, 99));
        seconds(world, 62);
        expect(ann.session.disagreeing, isNotEmpty);
      });
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

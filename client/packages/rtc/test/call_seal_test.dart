// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The keys of an encrypted call: which slot holds what, in which order, and what is said when one is missing.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_rtc/src/call_seal.dart';

import 'support/seal_fakes.dart';

const _missing = rtc.FrameCryptorState.FrameCryptorStateMissingKey;
const _own = 'me|';

void main() {
  late FakeCryptors cryptors;
  late List<(String, int)> without;
  late List<Object> broken;
  late CallSeal seal;

  void start() {
    cryptors = FakeCryptors();
    without = [];
    broken = [];
    seal = CallSeal(
      factory: cryptors,
      onFrameWithoutKey: (user, slot) => without.add((user, slot)),
      onBroken: broken.add,
    );
  }

  setUp(start);

  FakeSender sender() => FakeSender(cryptors.log, FakeTrack('mic'));
  FakeReceiver receiver(String id) {
    final peer = FakePeer(cryptors.log);
    return peer.byMid['0'] = FakeReceiver(peer, id);
  }

  test('nothing is ready without a key of its own', () async {
    await expectLater(seal.ready(), throwsA(isA<CallKeyMissing>()));
    seal.useOwnKey(1, keyNamed('a1'));
    await seal.ready();
  });

  test('a call whose key does not go in is not ready', () async {
    cryptors.takesKeys = false;
    seal.useOwnKey(1, keyNamed('a1'));
    await expectLater(seal.ready(), throwsA(isA<CallKeyMissing>()));
    expect(broken, hasLength(1));
  });

  test('a sender has its key and slot before it is switched on', () async {
    seal.useOwnKey(1, keyNamed('a1'));
    await seal.coverSender(sender());
    expect(cryptors.log, ['key $_own 1 a1', 'send slot 1', 'send on']);
  });

  test('a new key of its own goes in before any track uses its slot', () async {
    seal.useOwnKey(1, keyNamed('a1'));
    await seal.coverSender(sender());
    await seal.coverSender(sender());
    cryptors.log.clear();
    seal.useOwnKey(2, keyNamed('a2'));
    await seal.ready();
    expect(cryptors.log, ['key $_own 2 a2', 'send slot 2', 'send slot 2']);
  });

  test('a track published while the key changes gets the new key', () async {
    seal.useOwnKey(1, keyNamed('a1'));
    await seal.ready();
    cryptors.keyHold = Completer();
    seal.useOwnKey(2, keyNamed('a2'));
    final covering = seal.coverSender(sender());
    await pumpEventQueue();
    expect(cryptors.live, isEmpty);
    cryptors.keyHold!.complete();
    await covering;
    expect(cryptors.log.skip(1), ['key $_own 2 a2', 'send slot 2', 'send on']);
  });

  test('a track that cannot be moved to the new key ends the call', () async {
    seal.useOwnKey(1, keyNamed('a1'));
    await seal.coverSender(sender());
    cryptors.takesSlots = false;
    seal
      ..useOwnKey(2, keyNamed('a2'))
      ..useOwnKey(3, keyNamed('a3'));
    await pumpEventQueue();
    expect(broken, hasLength(1));
  });

  test('keys that came before anybody was named are handed over then',
      () async {
    seal
      ..setKey('bob', 1, keyNamed('b1'))
      ..setKey('bob', 2, keyNamed('b2'))
      ..clearSlot('bob', 1, keyNamed('noise'))
      ..named([('PA_1', 'bob'), ('PA_2', 'carol')]);
    await pumpEventQueue();
    expect(cryptors.slots, {('PA_1', 2): 'b2'});
  });

  test('a member who comes back under another id is heard with the same keys',
      () async {
    seal
      ..named([('PA_1', 'bob')])
      ..setKey('bob', 1, keyNamed('b1'))
      ..named([('PA_9', 'bob')])
      ..setKey('bob', 2, keyNamed('b2'));
    await pumpEventQueue();
    expect(cryptors.slots, {
      ('PA_1', 1): 'b1',
      ('PA_9', 1): 'b1',
      ('PA_1', 2): 'b2',
      ('PA_9', 2): 'b2',
    });
  });

  test('an id with a new name ends the call, also when both come at once',
      () async {
    for (final next in ['PA_1', 'PA_2']) {
      start();
      seal
        ..named([('PA_1', 'bob')])
        ..named([('PA_1', 'bob'), ('PA_9', 'bob')]);
      expect(broken, isEmpty);
      seal.named([(next, 'bob'), (next, 'carol')]);
      expect(broken, [isA<CallPeopleMixedUp>()]);
    }
  });

  test('nobody can have the id this app keeps its own keys under', () {
    seal.named([('me|', 'bob')]);
    expect(broken, [isA<CallPeopleMixedUp>()]);
  });

  test('an id stays with the member it was first given to', () async {
    seal
      ..named([('PA_1', 'bob')])
      ..named([('PA_1', 'carol')])
      ..setKey('carol', 1, keyNamed('c1'));
    await pumpEventQueue();
    expect(cryptors.slots, isEmpty);
  });

  test('a cleared slot holds noise, never the key, however late it is named',
      () async {
    seal
      ..named([('PA_1', 'bob')])
      ..setKey('bob', 1, keyNamed('b1'))
      ..clearSlot('bob', 1, keyNamed('noise'))
      ..useOwnKey(1, keyNamed('a1'))
      ..clearOwnSlot(1, keyNamed('noise'));
    await pumpEventQueue();
    expect(cryptors.slots.values.toSet(), {'noise'});
  });

  test('bad frames never switch a member off, and no frame passes unopened',
      () async {
    seal.useOwnKey(1, keyNamed('a1'));
    await seal.ready();
    final options = cryptors.options!;
    expect(options.failureTolerance, -1);
    expect(options.ratchetWindowSize, 0);
    expect(options.sharedKey, isFalse);
    expect(options.discardFrameWhenCryptorNotReady, isTrue);
    expect(options.uncryptedMagicBytes, hasLength(32));
    expect(options.keyDerivationAlgorithm, rtc.KeyDerivationAlgorithm.kHKDF);
  });

  group('frames without a key', () {
    void after(
      void Function(FakeCryptor cryptor) then, {
      List<(String, int)> expected = const [],
    }) =>
        fakeAsync((async) {
          start();
          seal
            ..named([('PA_1', 'bob')])
            ..setKey('bob', 15, keyNamed('b15'));
          unawaited(seal.coverReceiver(receiver('r'), 'PA_1'));
          async.flushMicrotasks();
          final cryptor = cryptors.live.single..says(_missing, id: 'PA_1');
          then(cryptor);
          async.elapse(const Duration(seconds: 2));
          expect(without, expected);
        });

    test('are told with the member and the slot after their newest',
        () => after((_) {}, expected: [('bob', 0)]));

    test('are not told when the key follows', () {
      after((_) => seal.setKey('bob', 0, keyNamed('b16')));
    });

    test('are not told when they open after all', () {
      after(
        (c) => c.says(rtc.FrameCryptorState.FrameCryptorStateOk, id: 'PA_1'),
      );
    });

    test('are not told once the call is over', () {
      after((_) => unawaited(seal.close()));
    });
  });

  test('closing frees every cryptor and then the keys, and takes no more',
      () async {
    seal.useOwnKey(1, keyNamed('a1'));
    await seal.coverSender(sender());
    cryptors.log.clear();
    await seal.close();
    seal.useOwnKey(2, keyNamed('a2'));
    await pumpEventQueue();
    expect(cryptors.log, ['send gone', 'keys gone']);
  });
}

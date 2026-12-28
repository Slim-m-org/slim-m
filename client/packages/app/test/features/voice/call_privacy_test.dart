// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a state of an encrypted call is worth showing: late enough to be real, and without blinking.
library;

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show ConflictException;
import 'package:slimm_app/src/features/auth/providers/server_identity_words.dart';
import 'package:slimm_app/src/features/voice/providers/call_check_words.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption_state.dart';
import 'package:slimm_app/src/features/voice/providers/call_privacy.dart';
import 'package:slimm_app/src/features/voice/providers/call_refusal.dart';

import '../../support/fake_call_encryption.dart';

void main() {
  late FakeCallEncryption fake;
  late List<CallPrivacy> shown;

  void run(void Function(FakeAsync time) body) => fakeAsync((time) {
    fake = FakeCallEncryption();
    shown = [];
    final container = ProviderContainer(overrides: fakeEncryption(fake));
    container.listen(
      callPrivacyProvider,
      (_, next) => shown.add(next),
      fireImmediately: true,
    );
    body(time);
    container.dispose();
    expect(time.pendingTimers, isEmpty);
  });

  const waiting = CallEncryptionPhase.waitingForKeys;
  void after(FakeAsync time, int ms) => time.elapse(Duration(milliseconds: ms));

  test('a short wait is never mentioned, a long one is', () {
    run((time) {
      fake.show(encryptedCall(phase: waiting, waiting: {'alice'}));
      after(time, 1500);
      expect(shown.last.connecting, isEmpty);
      expect(shown.last.isWaiting, isFalse);
      fake.show(encryptedCall());
      after(time, 10000);
      expect(shown.any((s) => s.isWaiting || s.connecting.isNotEmpty), isFalse);

      fake.show(encryptedCall(phase: waiting, waiting: {'alice'}));
      after(time, 2100);
      expect(shown.last.connecting, {'alice'});
      expect(shown.last.isWaiting, isFalse);
      after(time, 3000);
      expect(shown.last.isWaiting, isTrue);
    });
  });

  test('nobody is waited for in a call with nobody else', () {
    run((time) {
      fake.show(encryptedCall(phase: waiting, people: {}));
      after(time, 20000);
      expect(shown.last.isWaiting, isFalse);
    });
  });

  test('the list warning shows at once and does not blink', () {
    run((time) {
      fake.show(encryptedCall());
      for (var i = 0; i < 5; i++) {
        fake.show(encryptedCall(listsDiffer: {'alice'}));
        after(time, 0);
        expect(shown.last.hasListWarning, isTrue);
        after(time, 1000);
        fake.show(encryptedCall());
        after(time, 1000);
      }
      final first = shown.indexWhere((s) => s.hasListWarning);
      expect(shown.skip(first).every((s) => s.hasListWarning), isTrue);
      after(time, 3000);
      expect(shown.last.hasListWarning, isFalse);
    });
  });

  test('the lock waits for the first proof and then stays for the call', () {
    run((time) {
      fake.show(encryptedCall(phase: waiting));
      after(time, 0);
      expect(shown.last.isEncrypted, isFalse);
      fake.show(encryptedCall());
      after(time, 0);
      expect(shown.last.isEncrypted, isTrue);
      fake.show(encryptedCall(phase: waiting));
      after(time, 0);
      expect(shown.last.isEncrypted, isTrue);
      fake.show(const CallEncryptionState());
      after(time, 0);
      expect(shown.last, const CallPrivacy());
    });
  });

  test('a warning of one call does not follow into the next', () {
    run((time) {
      fake.show(encryptedCall(listsDiffer: {'alice'}));
      after(time, 0);
      fake.show(encryptedCall(channelId: 'channel-2'));
      after(time, 0);
      expect(shown.last.channelId, 'channel-2');
      expect(shown.last.hasListWarning, isFalse);
    });
  });

  test('somebody turned away is no longer mentioned once they are here', () {
    run((time) {
      fake.show(encryptedCall(people: {}, keptOut: {'bob'}));
      after(time, 0);
      expect(shown.last.turnedAway, {'bob'});
      fake.show(encryptedCall(people: {'bob'}, keptOut: {'bob'}));
      after(time, 0);
      expect(shown.last.turnedAway, isEmpty);
    });
  });

  test(
    'the words are five and the same for the same people in any order',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final make = container.read(checkWordsMakerProvider);
      final cards = [
        for (var i = 0; i < 3; i++) base64.encode(List.filled(32, i)),
      ];
      final words = await make({...cards});
      expect(words, hasLength(5));
      expect(bip39Words, containsAll(words));
      expect(await make({...cards.reversed}), words);
      expect(await make({cards[0], cards[1]}), isNot(words));
    },
  );

  group('the words while people come and go', () {
    late FakeCallEncryption fake;
    late List<Completer<List<String>>> runs;
    late List<Set<String>> asked;
    late List<AsyncValue<List<String>>> seen;

    void look(void Function(FakeAsync time) body) => fakeAsync((time) {
      fake = FakeCallEncryption();
      runs = [];
      asked = [];
      seen = [];
      final container = ProviderContainer(
        overrides: [
          callEncryptionProvider.overrideWith(() => fake),
          checkWordsMakerProvider.overrideWithValue((cards) {
            asked.add(cards);
            runs.add(Completer());
            return runs.last.future;
          }),
        ],
      );
      container.listen(
        callCheckWordsProvider,
        (_, next) => seen.add(next),
        fireImmediately: true,
      );
      body(time);
      container.dispose();
      expect(time.pendingTimers, isEmpty);
    });

    void people(FakeAsync time, Set<String> others) {
      fake.show(encryptedCall(people: others));
      time.flushMicrotasks();
    }

    void finish(FakeAsync time, List<String> words) {
      runs.last.complete(words);
      time.flushMicrotasks();
    }

    test('three quick changes give one run and never old words', () {
      look((time) {
        people(time, {'alice'});
        time.elapse(checkWordsWait);
        finish(time, ['old']);
        expect(seen.last.valueOrNull, ['old']);

        final before = seen.length;
        for (final others in [
          {'alice', 'bob'},
          {'bob'},
          {'bob', 'cem'},
        ]) {
          people(time, others);
          expect(seen.last.hasValue, isFalse);
          time.elapse(checkWordsWait ~/ 2);
        }
        expect(runs, hasLength(1));
        time.elapse(checkWordsWait);
        expect(asked.last, {'own', 'bob', 'cem'});
        finish(time, ['new']);
        time.elapse(checkWordsWait);
        expect(runs, hasLength(2));
        expect(seen.last.valueOrNull, ['new']);
        expect(
          seen.skip(before).map((words) => words.valueOrNull),
          isNot(contains(['old'])),
        );
      });
    });

    test('a change during a run waits for its end and drops its words', () {
      look((time) {
        people(time, {'alice'});
        time.elapse(checkWordsWait);
        people(time, {'alice', 'bob'});
        time.elapse(checkWordsWait * 2);
        expect(runs, hasLength(1), reason: 'never two runs at a time');
        finish(time, ['old']);
        expect(runs, hasLength(2));
        expect(seen.last.hasValue, isFalse);
        finish(time, ['new']);
        expect(seen.map((words) => words.valueOrNull).nonNulls, [
          ['new'],
        ]);
      });
    });

    test('the end of the call takes the words away', () {
      look((time) {
        people(time, {'alice'});
        time.elapse(checkWordsWait);
        finish(time, ['old']);
        fake.show(const CallEncryptionState());
        time.flushMicrotasks();
        expect(seen.last.hasValue, isFalse);
        time.elapse(checkWordsWait * 2);
        expect(runs, hasLength(1));
      });
    });

    test('a change of anything but the people keeps the words', () {
      look((time) {
        people(time, {'alice'});
        time.elapse(checkWordsWait);
        finish(time, ['same']);
        fake.show(encryptedCall(cannotDecrypt: {'alice'}));
        time.elapse(checkWordsWait * 2);
        expect(seen.last.valueOrNull, ['same']);
        expect(runs, hasLength(1));
      });
    });
  });

  test('a refusal says what somebody can do on this app', () {
    String? said(String code, {bool canEncrypt = true, bool browser = false}) =>
        callRefusalMessage(
          ConflictException('server words', code: code),
          canEncrypt: canEncrypt,
          isBrowser: browser,
        );
    expect(
      said('call_is_encrypted', canEncrypt: false, browser: true),
      'This call is encrypted. Join it in the slim-m app.',
    );
    expect(
      said('call_is_encrypted'),
      'This call is encrypted. Update this app to join.',
    );
    expect(
      said('call_is_encrypted', canEncrypt: false),
      'This call is encrypted. This app cannot join it yet.',
    );
    expect(
      said('encrypted_call_full'),
      'This call is full. Encrypted calls hold 50 people.',
    );
    expect(said('on_call_elsewhere'), isNull);
  });
}

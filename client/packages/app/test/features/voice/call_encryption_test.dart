// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which calls this app encrypts, and how one ends that it cannot go on encrypting.
library;

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption_state.dart';
import 'package:slimm_rtc/rtc.dart';

import 'support/encrypted_call_lab.dart';

void main() {
  final lab = EncryptedCallLab();

  lab.run(
    'an encrypted call is sealed, with the first key in before it joins',
    (async) {
      lab.start(async);
      lab.join(async);
      expect(
        lab.to('POST', '/token').single.url.queryParameters['encryption'],
        '1',
      );
      expect(lab.session.seal, same(lab.seal));
      expect(lab.seal.orders, ['own 1']);
      expect(lab.shown().phase, CallEncryptionPhase.encrypted);
    },
  );

  lab.run('a server that says nothing gets the call it always got', (async) {
    lab.start(async);
    lab.call = null;
    lab.join(async);
    expect(lab.session.state, VoiceSessionState.connected);
    expect(lab.session.seal, isNull);
    expect(lab.seal.orders, isEmpty);
    expect(lab.to('POST', '/heartbeat').single.url.queryParameters, isEmpty);
    expect(lab.shown(), const CallEncryptionState());
  });

  lab.run('an app that cannot encrypt asks as it always did', (async) {
    lab.start(async, version: null);
    lab.call = null;
    lab.join(async);
    expect(lab.to('POST', '/token').single.url.queryParameters, isEmpty);
  });

  lab.run('heartbeats and the goodbye name the card', (async) {
    lab.start(async);
    lab.join(async);
    unawaited(lab.controller.leave());
    async.flushMicrotasks();
    final beat = lab
        .to('POST', '/heartbeat')
        .first
        .url
        .queryParameters['card_id'];
    expect(beat, hasLength(64));
    expect(
      lab.to('DELETE', '/heartbeat').single.url.queryParameters['card_id'],
      beat,
    );
  });

  lab.run('once the room is gone the keys are noise and nothing is shown', (
    async,
  ) {
    lab.start(async);
    lab.join(async);
    unawaited(lab.controller.leave());
    async.flushMicrotasks();
    lab.seal.onClosed!();
    expect(lab.seal.orders.last, 'own noise 1');
    expect(lab.shown(), const CallEncryptionState());
  });

  group('is not joined', () {
    void refused(String why, FakeAsync async) {
      lab.join(async);
      async.elapse(const Duration(seconds: 6));
      expect(lab.session.state, VoiceSessionState.idle);
      expect(lab.controller.state.error, contains(why));
      expect(lab.shown().phase, CallEncryptionPhase.notPossible);
      expect(lab.shown().reason, contains(why));
    }

    lab.run('without the key of the Space', (async) {
      lab.start(async, hasServerKey: false);
      refused('has not checked this Space', async);
    });

    lab.run('while the app does not know the conversation', (async) {
      lab.start(async, knowsChannel: false);
      refused('does not know the conversation', async);
    });

    lab.run('by an app that cannot encrypt', (async) {
      lab.start(async, version: null);
      refused('cannot join end-to-end encrypted calls', async);
    });
  });

  group('people', () {
    void bobComes() => lab.events.add(
      CallKeysChanged(
        channelId: channelId,
        callId: callId,
        news: CallCardAdded(
          person: CallPerson.tryParse(Map<String, dynamic>.from(lab.bobsCard))!,
        ),
      ),
    );

    /// Bob's key, sealed for the card this app brought.
    void bobsKeyComes() {
      final mine = jsonDecode(lab.to('PUT', '/voice/card').last.body) as Map;
      lab.events.add(
        CallKeysChanged(
          channelId: channelId,
          callId: callId,
          news: CallKeySent(
            fromCard: lab.bobsCardId,
            toCard: lab
                .to('POST', '/heartbeat')
                .first
                .url
                .queryParameters['card_id']!,
            number: 1,
            sealed: lab.crypto.sealKey(
              from: base64.decode(lab.bobsCard['card']! as String),
              to: base64.decode(mine['card'] as String),
              fromSecret: lab.bobsPair.secret,
              number: 1,
              secret: lab.crypto.random(32),
              order: 1,
              list: lab.crypto.random(32),
            ),
          ),
        ),
      );
    }

    Iterable<http.Request> keysSent() => lab.to('POST', '/voice/keys');

    lab.run('a member gets a new key, and lacks theirs until it comes', (
      async,
    ) {
      lab.start(async);
      lab.join(async);
      lab.people = [lab.bobsCard];
      bobComes();
      async.elapse(const Duration(seconds: 1));
      expect(keysSent().last.body, contains(lab.bobsCardId));
      expect(lab.shown().waiting, {bobId});
      expect(lab.shown().phase, CallEncryptionPhase.waitingForKeys);
      async.elapse(const Duration(seconds: 5));
      expect(lab.shown().waiting, isEmpty);
      expect(lab.shown().cannotDecrypt, {bobId});
    });

    lab.run('a person is noted once their key is here, not before', (async) {
      lab.start(async);
      lab.join(async);
      lab.people = [lab.bobsCard];
      bobComes();
      async.elapse(const Duration(seconds: 1));
      expect(lab.kept(async), [channelId]);
      bobsKeyComes();
      async.elapse(const Duration(seconds: 1));
      expect(lab.shown().waiting, isEmpty);
      expect(lab.kept(async), [channelId, bobId]);
    });

    lab.run('somebody who is no member gets no key until they are one', (
      async,
    ) {
      lab.start(async);
      lab.rows.add(lab.row(members: []));
      lab.join(async);
      lab.people = [lab.bobsCard];
      bobComes();
      async.elapse(const Duration(seconds: 1));
      expect(keysSent().where((r) => r.body.contains(lab.bobsCardId)), isEmpty);
      expect(lab.shown().cannotDecrypt, {bobId});
      lab.rows.add(lab.row());
      async.elapse(const Duration(seconds: 1));
      expect(keysSent().last.body, contains(lab.bobsCardId));
    });

    lab.run('a member who leaves is followed by a new key of our own', (async) {
      lab.start(async);
      lab.join(async);
      lab.people = [lab.bobsCard];
      bobComes();
      async.elapse(const Duration(seconds: 15));
      lab.seal.orders.clear();
      lab.people = [];
      lab.events.add(
        CallKeysChanged(
          channelId: channelId,
          callId: callId,
          news: CallCardGone(userId: bobId, cardId: lab.bobsCardId),
        ),
      );
      async.elapse(const Duration(seconds: 2));
      expect(lab.seal.orders.where((o) => RegExp(r'^own \d').hasMatch(o)), [
        hasLength(5),
      ]);
    });

    lab.run('nobody heard: one new join by itself, then a button', (async) {
      lab.start(async);
      lab.join(async);
      lab.people = [lab.bobsCard];
      bobComes();
      async.elapse(const Duration(seconds: 11));
      expect(lab.to('POST', '/token'), hasLength(2));
      async.elapse(const Duration(seconds: 30));
      expect(lab.to('POST', '/token'), hasLength(2));
      expect(lab.shown().isDeaf, isTrue);
    });

    lab.run('one turned away because their app cannot encrypt is named', (
      async,
    ) {
      lab.start(async);
      lab.join(async);
      lab.events.add(
        const CallKeysChanged(
          channelId: channelId,
          callId: callId,
          news: CallKeptOut(userId: bobId),
        ),
      );
      async.flushMicrotasks();
      expect(lab.shown().keptOut, {bobId});
    });
  });

  group('the call ends', () {
    lab.run('when something could not be encrypted, and says so', (async) {
      lab.start(async);
      lab.join(async);
      lab.seal.onBroken!(const CallKeyMissing());
      async.elapse(const Duration(seconds: 1));
      expect(lab.session.leaveCalls, 1);
      expect(lab.controller.state.state, VoiceSessionState.failed);
      expect(lab.controller.state.error, contains('could not encrypt'));
      expect(lab.shown().phase, CallEncryptionPhase.notPossible);
      expect(lab.to('DELETE', '/heartbeat'), hasLength(1));
      expect(lab.seal.orders.last, 'own noise 1');
    });

    lab.run('and its room too, when joining again is refused', (async) {
      lab.start(async);
      lab.join(async);
      lab.call = {
        'call_id': callId,
        'encrypted': false,
        'normal_because': 'app',
      };
      unawaited(
        lab.harness.container
            .read(callEncryptionProvider.notifier)
            .host!
            .joinAgain(channelId),
      );
      async.elapse(const Duration(seconds: 1));
      expect(lab.session.leaveCalls, 1);
      expect(lab.session.state, isNot(VoiceSessionState.connected));
      expect(lab.shown().phase, CallEncryptionPhase.askFirst);
    });

    lab.run('without a word on encryption once the connection is lost', (
      async,
    ) {
      lab.start(async);
      lab.join(async);
      lab.session.emitState(VoiceSessionState.failed);
      async.flushMicrotasks();
      expect(lab.shown(), const CallEncryptionState());
      expect(lab.seal.orders.last, 'own noise 1');
    });

    lab.run('when the account joins on another device, and stays ended', (
      async,
    ) {
      lab.start(async);
      lab.join(async);
      final mine = lab.to('POST', '/heartbeat').first;
      lab.events.add(
        CallKeysChanged(
          channelId: channelId,
          callId: callId,
          news: CallCardAdded(
            person: CallPerson.tryParse({...lab.bobsCard, 'user_id': annId})!,
            replaces: mine.url.queryParameters['card_id'],
          ),
        ),
      );
      async.elapse(const Duration(minutes: 2));
      expect(lab.session.leaveCalls, 1);
      expect(lab.controller.state.error, contains('another device'));
      expect(lab.to('POST', '/token'), hasLength(1));
    });
  });
}

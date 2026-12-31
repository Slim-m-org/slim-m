// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which normal calls are asked about first, and which are joined as they always were.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption_state.dart';
import 'package:slimm_app/src/features/voice/providers/encrypted_before.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_rtc/rtc.dart';

import 'support/encrypted_call_lab.dart';

void main() {
  final lab = EncryptedCallLab();

  void normal(String because) => lab.call = {
    'call_id': callId,
    'encrypted': false,
    'normal_because': because,
  };

  void expectAsked(FakeAsync async) {
    expect(lab.shown().phase, CallEncryptionPhase.askFirst);
    expect(lab.controller.state.error, contains('is not encrypted'));
  }

  lab.run('between two people waits for a yes, then joins without a seal', (
    async,
  ) {
    lab.start(async);
    normal('app');
    lab.join(async);
    expect(lab.session.state, VoiceSessionState.idle);
    expectAsked(async);
    lab.harness.container
        .read(callEncryptionProvider.notifier)
        .agreeTo(channelId);
    lab.join(async);
    expect(
      lab.to('POST', '/token').last.url.queryParameters['not_encrypted'],
      'true',
    );
    expect(lab.session.state, VoiceSessionState.connected);
    expect(lab.session.seal, isNull);
    expect(lab.shown().phase, CallEncryptionPhase.off);
    expect(lab.shown().normalBecause, NormalCallReason.app);
  });

  lab.run('asks the next person too, whatever the last one said yes to', (
    async,
  ) {
    lab.start(async);
    normal('app');
    lab.join(async);
    lab.harness.container
        .read(callEncryptionProvider.notifier)
        .agreeTo(channelId);
    lab.harness.container.read(sessionProvider)
      ..clear()
      ..set(
        const TokenPair(
          userId: bobId,
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      );
    async.flushMicrotasks();
    expect(lab.shown().phase, CallEncryptionPhase.off);
    lab.join(async);
    expect(lab.session.state, VoiceSessionState.idle);
    expectAsked(async);
  });

  lab.run('never follows an encrypted one unasked, whatever the reason', (
    async,
  ) {
    lab.start(async);
    lab.join(async);
    normal('space');
    lab.session
      ..seal = null
      ..emitState(VoiceSessionState.idle);
    lab.join(async);
    expect(lab.session.seal, isNull);
    expectAsked(async);
  });

  lab.run('is asked about where a moderator moves an encrypted one', (async) {
    lab.start(async);
    lab.join(async);
    normal('channel');
    lab.harness.container
        .read(callEncryptionProvider.notifier)
        .movesTo(otherId);
    unawaited(lab.controller.joinMoved(otherId));
    async.flushMicrotasks();
    expectAsked(async);
  });

  void expectJoined() {
    expect(lab.session.state, VoiceSessionState.connected);
    expect(lab.session.seal, isNull);
  }

  void hangUp(FakeAsync async) {
    unawaited(lab.controller.leave());
    async.flushMicrotasks();
  }

  void agree() => lab.harness.container
      .read(callEncryptionProvider.notifier)
      .agreeTo(channelId);

  lab.run('is asked about after a restart, whatever the reason', (async) {
    lab.start(async);
    lab.join(async);
    final before = lab.kept(async)!;
    expect(before, [channelId]);
    for (final because in ['space', 'channel', null]) {
      lab.start(async, before: before);
      because == null ? lab.call = null : normal(because);
      lab.join(async);
      expect(lab.session.state, VoiceSessionState.idle, reason: because);
      expectAsked(async);
    }
  });

  lab.run('is not asked about once a sign-out took the note', (async) {
    lab.start(async);
    lab.join(async);
    lab.session
      ..seal = null
      ..emitState(VoiceSessionState.idle);
    hangUp(async);
    final session = lab.harness.container.read(sessionProvider);
    final ann = session.tokens!;
    session.clear();
    unawaited(
      SharedPreferences.getInstance().then(
        (prefs) => prefs.remove(encryptedBeforeKey(annId)),
      ),
    );
    async.flushMicrotasks();
    session.set(ann);
    async.flushMicrotasks();
    normal('space');
    lab.join(async);
    expectJoined();
    expect(lab.kept(async), isNull);
  });

  lab.run('is asked about with that person in another conversation', (async) {
    lab.start(async, before: [bobId]);
    normal('space');
    lab.join(async);
    expectAsked(async);
  });

  lab.run('is asked about each time: one yes counts for one call', (async) {
    lab.start(async, before: [channelId]);
    normal('space');
    agree();
    lab.join(async);
    expectJoined();
    expect(lab.kept(async), [channelId]);
    hangUp(async);
    lab.join(async);
    expectAsked(async);
  });

  lab.run('is asked about again when the join agreed to failed', (async) {
    lab.start(async, before: [channelId]);
    normal('space');
    agree();
    lab.instead = (request) => request.url.path.endsWith('/token')
        ? http.Response('{"error": "busy"}', 503)
        : null;
    lab.join(async);
    lab.instead = null;
    lab.join(async);
    expect(
      lab.to('POST', '/token').last.url.queryParameters,
      isNot(contains('not_encrypted')),
    );
    expectAsked(async);
  });

  lab.run('is asked about again when a join elsewhere came between', (async) {
    lab.start(async, before: [channelId]);
    normal('space');
    agree();
    lab.join(async, otherId);
    lab.join(async);
    expectAsked(async);
  });

  lab.run('agreed to comes back by itself after a lost connection', (async) {
    lab.start(async, before: [channelId]);
    normal('space');
    agree();
    lab.join(async);
    lab.session.dropWith(VoiceDisconnect.connectionLost);
    async.elapse(const Duration(minutes: 1));
    expect(lab.to('POST', '/token').length, greaterThan(1));
    expectJoined();
  });

  lab.run('that takes its place on a lost connection is asked about', (async) {
    lab.start(async, before: [channelId]);
    normal('space');
    agree();
    lab.join(async);
    lab.call = {...lab.call!, 'call_id': otherId};
    lab.session.dropWith(VoiceDisconnect.connectionLost);
    async.elapse(const Duration(minutes: 1));
    expect(lab.session.state, isNot(VoiceSessionState.connected));
    expectAsked(async);
  });

  lab.run('is asked about at once where the app does not know the channel', (
    async,
  ) {
    lab.start(async, knowsChannel: false);
    lab.rows.add(null);
    normal('channel');
    lab.join(async);
    expectAsked(async);
  });

  lab.run('waits a second at most for the channel to be known', (async) {
    lab.start(async, knowsChannel: false);
    normal('space');
    lab.join(async);
    async.elapse(const Duration(seconds: 1));
    expect(lab.session.state, VoiceSessionState.connected);
  });

  lab.run('elsewhere is joined unasked, also from a server that says nothing', (
    async,
  ) {
    lab.start(async, before: ['somewhere else']);
    lab.call = null;
    lab.join(async);
    expectJoined();
  });

  lab.run('with a silent server never waits for the channel', (async) {
    lab.start(async, knowsChannel: false);
    lab.call = null;
    lab.join(async);
    expectJoined();
  });

  lab.run('in a channel is joined as before', (async) {
    lab.start(async);
    normal('channel');
    lab.join(async, otherId);
    expect(lab.session.state, VoiceSessionState.connected);
    expect(lab.session.seal, isNull);
  });
}

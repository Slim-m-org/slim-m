// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The app waking after a night asleep, in the real shell at phone width against a server that counts:
/// one refresh, each read once, nothing refused, and a voice page that can be joined.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/join_when_back.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/routing/call_press.dart';
import 'package:slimm_app/src/routing/routes.dart';

import '../support/wake_up_phone.dart';
import '../support/wake_up_server.dart';

const _unknownRoster = "Can't see who is here.";

void _expectNoVoiceError(WidgetTester tester) {
  expect(find.text(_unknownRoster), findsNothing);
  _expectNoHold(tester);
}

void _expectNoHold(WidgetTester tester) {
  for (final hold in JoinHold.values) {
    expect(find.text(hold.message), findsNothing);
  }
}

/// Each asked for before the socket is up and again after it, since the first answer is what the page opens with.
const _readTwice = {'/me', '/notifications/schedule'};

void main() {
  testWidgets('a cold start with a lapsed token, then a voice channel', (
    tester,
  ) async {
    final server = WakeUpServer(voiceChannels: 12);
    final phone = await launchWakeUpPhone(tester, server);
    await phone.untilLive();
    phone.router.go(Routes.channel('voice-3'), extra: CallPress());
    await phone.pass(const Duration(seconds: 3));

    _expectNoVoiceError(tester);
    expect(phone.container.read(voiceControllerProvider).channelId, 'voice-3');
    phone.expectCalm('cold, a voice channel at once', atMost: 54);
    await phone.close();
  });

  testWidgets('a cold start that stays on the list', (tester) async {
    final server = WakeUpServer(voiceChannels: 12);
    server.inCall['voice-0'] = ['u-ada'];
    final phone = await launchWakeUpPhone(tester, server);
    await phone.untilLive();
    await phone.pass(const Duration(seconds: 1));
    expect(phone.inCall('voice-0'), ['u-ada']);
    await phone.pass(const Duration(seconds: 2));

    phone.expectCalm('cold, on the list', atMost: 42);
    expect(server.readAgain.keys, unorderedEquals(_readTwice));
    await phone.close();
  });

  for (final (name, ends) in [
    ('ended', (WakeUpSocket socket) => socket.ends()),
    ('went mute long ago', (WakeUpSocket socket) => socket.dies()),
  ]) {
    testWidgets('back from the background, the socket $name', (tester) async {
      final server = WakeUpServer(voiceChannels: 12);
      final phone = await launchWakeUpPhone(tester, server);
      await phone.pass(const Duration(seconds: 5));
      phone.sleep();
      ends(server.sockets.last);
      await phone.pass(const Duration(seconds: 60));
      server.lapse(phone.container.read(sessionProvider));
      server.inCall['voice-0'] = ['u-ada'];
      server.served.clear();
      phone.wake();
      await phone.pass(const Duration(seconds: 2));
      expect(phone.inCall('voice-0'), ['u-ada']);
      await phone.pass(const Duration(seconds: 7));

      phone.expectCalm('back, the socket $name', atMost: 36);
      expect(server.readAgain, isEmpty);
      await phone.close();
    });
  }

  testWidgets('back to a socket that looks alive but is not', (tester) async {
    final server = WakeUpServer(voiceChannels: 12);
    final phone = await launchWakeUpPhone(tester, server);
    await phone.pass(const Duration(seconds: 5));
    phone.sleep();
    await phone.pass(const Duration(seconds: 1));
    server.sockets.last.dies();
    server.lapse(phone.container.read(sessionProvider));
    server.inCall['voice-0'] = ['u-ada'];
    server.served.clear();
    phone.wake();
    expect(phone.container.read(syncControllerProvider), SyncStatus.live);
    // The check of the socket takes longer than who is in a call may wait.
    await phone.pass(const Duration(milliseconds: 2500));
    expect(phone.inCall('voice-0'), ['u-ada']);
    await phone.pass(const Duration(seconds: 8));

    phone.expectCalm('back, a dead socket', atMost: 50);
    await phone.close();
  });

  testWidgets('a voice channel opened while the account has no reads left', (
    tester,
  ) async {
    final server = WakeUpServer(voiceChannels: 3);
    final phone = await launchWakeUpPhone(tester, server);
    await phone.pass(const Duration(seconds: 10));
    server.spendReads();
    server.served.clear();
    phone.router.go(Routes.channel('voice-1'), extra: CallPress());
    for (var i = 0; i < 100; i++) {
      await phone.pass(const Duration(milliseconds: 100));
      _expectNoHold(tester);
    }
    _expectNoVoiceError(tester);
    expect(server.withStatus(429), greaterThan(0));
    expect(phone.container.read(voiceControllerProvider).channelId, 'voice-1');
    await phone.close();
  });
}

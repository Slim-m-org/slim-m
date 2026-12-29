// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A voice channel tapped in the phone's channel drawer connects though its checks take two seconds.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/routing/routes.dart';

import '../support/wake_up_phone.dart';
import '../support/wake_up_server.dart';

void main() {
  for (final (what, from) in [
    ('from a text channel', Routes.channel('text-0')),
    ('from its own details', Routes.channel('voice-0', openDetails: true)),
    ('from its own page, left before', Routes.channel('voice-0')),
  ]) {
    testWidgets('tapped $what', (tester) async {
      final server = WakeUpServer(voiceChannels: 2);
      final phone = await launchWakeUpPhone(tester, server);
      await phone.pass(const Duration(seconds: 3));
      final voice = phone.container.read(voiceControllerProvider.notifier);
      phone.router.go(from);
      await phone.pass(const Duration(seconds: 1));
      if (voice.state.channelId != null) {
        await voice.leave();
        await phone.pass(const Duration(seconds: 1));
        phone.router.go(from);
        await phone.pass(const Duration(seconds: 6));
      }
      expect(voice.state.channelId, isNull);
      server.intercept = (request) async {
        if (request.url.path.endsWith('/voice/roster')) {
          await Future<void>.delayed(const Duration(seconds: 2));
        }
        return null;
      };
      await tester.dragFrom(const Offset(2, 400), const Offset(300, 0));
      await phone.pass(const Duration(seconds: 1));
      final row = find.text('room 0').hitTestable().last;
      final drawer = Scaffold.of(tester.element(row));
      expect(drawer.isDrawerOpen, isTrue);
      await tester.tap(row);
      await phone.pass(const Duration(seconds: 5));
      final channel = voice.state.channelId;
      final stillOpen = drawer.isDrawerOpen;
      await phone.close();
      expect(stillOpen, isFalse);
      expect(channel, 'voice-0');
    });
  }
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The encrypted calls switches: of a channel, of the Space, and in Create channel; none of them where the server has no such calls.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_settings_call_encryption_section.dart';
import 'package:slimm_app/src/features/channels/widgets/create_channel_sheet.dart';
import 'package:slimm_app/src/features/settings/screens/admin/encrypted_calls_section.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../support/call_encryption_settings_fixture.dart';

const _channel = ChannelCallEncryptionSection(channelId: 'c1');
const _space = EncryptedCallsSection();

Finder _toggle(String label) =>
    find.byWidgetPredicate((w) => w is AppToggle && w.semanticLabel == label);

bool _isOn(WidgetTester tester, String label) =>
    tester.widget<AppToggle>(_toggle(label)).value;

bool _canPress(WidgetTester tester, String label) =>
    tester.widget<AppToggle>(_toggle(label)).onChanged != null;

const _channelToggle = 'Encrypt the calls in this channel';
const _spaceToggle = 'Allow encrypted calls';

void main() {
  for (final available in ['off', 'direct']) {
    testWidgets('no channel switch while the server says $available', (
      tester,
    ) async {
      await pumpEncryptionSettings(
        tester,
        EncryptionSettingsServer(available: available),
        _channel,
      );
      expect(find.textContaining('ncrypted'), findsNothing);
      expect(tester.getSize(find.byWidget(_channel)).height, 0);
    });
  }

  testWidgets('no Space card while the server has no encrypted calls', (
    tester,
  ) async {
    await pumpEncryptionSettings(
      tester,
      EncryptionSettingsServer(available: 'off'),
      _space,
    );
    expect(find.textContaining('ncrypted'), findsNothing);
    expect(tester.getSize(find.byWidget(_space)).height, 0);
  });

  testWidgets('turning a channel on says what is given up and is sent', (
    tester,
  ) async {
    final server = EncryptionSettingsServer();
    await pumpEncryptionSettings(tester, server, _channel);
    expect(find.text(encryptedCallsGiveUp), findsOneWidget);
    expect(_isOn(tester, _channelToggle), isFalse);
    await tester.tap(_toggle(_channelToggle));
    await pumpFrames(tester, frames: 30);
    expect(server.sent, [
      {'call_encrypted': true},
    ]);
    expect(_isOn(tester, _channelToggle), isTrue);
  });

  testWidgets('a refused change goes back and says so', (tester) async {
    final server = EncryptionSettingsServer(refusesPatch: true);
    await pumpEncryptionSettings(tester, server, _channel);
    await tester.tap(_toggle(_channelToggle));
    await pumpFrames(tester, frames: 30);
    expect(_isOn(tester, _channelToggle), isFalse);
    expect(find.textContaining('change encrypted calls'), findsOneWidget);
  });

  testWidgets('a running call keeps what it has', (tester) async {
    await pumpEncryptionSettings(
      tester,
      EncryptionSettingsServer(isRunning: true),
      _channel,
    );
    expect(find.text('A change starts with the next call.'), findsOneWidget);
  });

  for (final (who, permissions) in [
    ('an administrator', Perm.manageServer | Perm.manageChannels),
    ('a channel manager', Perm.manageChannels),
  ]) {
    testWidgets(
      '$who sees that the Space forbids it and may only turn it off',
      (tester) async {
        final server = EncryptionSettingsServer(
          isAllowed: false,
          isChannelOn: true,
        );
        await pumpEncryptionSettings(
          tester,
          server,
          _channel,
          permissions: permissions,
        );
        expect(find.text(encryptedCallsForbidden), findsOneWidget);
        expect(_canPress(tester, _channelToggle), isTrue);
        await tester.tap(_toggle(_channelToggle));
        await pumpFrames(tester, frames: 30);
        expect(server.isChannelOn, isFalse);
      },
    );
  }

  testWidgets('a forbidden switch that is off cannot be turned on', (
    tester,
  ) async {
    await pumpEncryptionSettings(
      tester,
      EncryptionSettingsServer(isAllowed: false),
      _channel,
    );
    expect(_canPress(tester, _channelToggle), isFalse);
  });

  testWidgets('the Space switch says what new channels start with', (
    tester,
  ) async {
    final server = EncryptionSettingsServer();
    await pumpEncryptionSettings(tester, server, _space);
    expect(
      find.text(
        'New voice channels start encrypted. Change it in the channel.',
      ),
      findsOneWidget,
    );
    await tester.tap(_toggle(_spaceToggle));
    await pumpFrames(tester, frames: 30);
    expect(server.sent, [
      {'allowed': false},
    ]);
    expect(
      find.text('Every call is a normal one. Members can see that.'),
      findsOneWidget,
    );
  });

  testWidgets('a Space that transcribes every call starts channels normal', (
    tester,
  ) async {
    await pumpEncryptionSettings(
      tester,
      EncryptionSettingsServer(transcription: 'always'),
      _space,
    );
    expect(
      find.text(
        'New voice channels start normal, because calls are transcribed.',
      ),
      findsOneWidget,
    );
  });

  group('Create channel', () {
    Future<void> open(
      WidgetTester tester,
      EncryptionSettingsServer server,
    ) async {
      await pumpEncryptionSettings(
        tester,
        server,
        Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showCreateChannelSheet(context, initialKind: 'voice'),
            child: const Text('open'),
          ),
        ),
        size: const Size(800, 1200),
      );
      await tester.tap(find.text('open'));
      await pumpFrames(tester, frames: 30);
    }

    testWidgets('starts as the Space starts them and sends a change', (
      tester,
    ) async {
      final server = EncryptionSettingsServer();
      await open(tester, server);
      expect(_isOn(tester, _channelToggle), isTrue);
      await tester.tap(_toggle(_channelToggle));
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is AppInput && w.placeholder == 'Channel name',
        ),
        'lounge',
      );
      await tester.pump();
      await tester.tap(find.text('Create channel'));
      await waitUntil(
        tester,
        () => server.sent.isNotEmpty,
        reason: 'nothing was sent',
      );
      expect(server.sent.single['call_encrypted'], isFalse);
    });

    testWidgets('has no switch where the server has none', (tester) async {
      await open(tester, EncryptionSettingsServer(available: 'off'));
      expect(find.text('Lobby'), findsOneWidget);
      expect(_toggle(_channelToggle), findsNothing);
    });
  });
}

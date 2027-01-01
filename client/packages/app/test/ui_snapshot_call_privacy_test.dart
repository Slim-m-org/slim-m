// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The screens of an encrypted call at phone and desktop size. PNGs are written
/// only under SLIMM_UI_SNAPSHOTS=1; otherwise this asserts they lay out.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show NormalCallReason;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_settings_call_encryption_section.dart';
import 'package:slimm_app/src/features/channels/widgets/create_channel_sheet.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/settings/screens/admin/encrypted_calls_row.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';
import 'package:slimm_app/src/features/voice/providers/call_check_words.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption_state.dart';
import 'package:slimm_app/src/features/voice/providers/call_privacy.dart';
import 'package:slimm_app/src/features/voice/providers/voice_health.dart';
import 'package:slimm_app/src/features/voice/providers/voice_ping.dart';
import 'package:slimm_app/src/features/voice/widgets/call_privacy_details.dart';
import 'package:slimm_app/src/features/voice/widgets/call_privacy_mark.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceParticipant;

import 'features/voice/voice_controller_harness.dart' show voiceApi;
import 'support/async_wait.dart';
import 'support/call_encryption_settings_fixture.dart';
import 'support/call_header_fixture.dart';
import 'support/fake_call_encryption.dart';
import 'ui_snapshot_support.dart';

const _longName = 'Maximiliana Alexandrowna von Hohenlohe-Langenburg';

const _sizes = {'phone': (390.0, 844.0), 'desktop': (1400.0, 900.0)};

void main() {
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final members = [
    callProfile('me', 'Me'),
    callProfile('alice', 'Alice'),
    callProfile('nadia', 'Nadia'),
    callProfile('max', _longName),
  ];

  void picture(
    String name,
    CallEncryptionState state, {
    bool withDetails = false,
    bool opensRest = false,
    double textScale = 1,
    List<VoiceParticipant> others = const [callAlice],
    http.Client? client,
    bool connects = true,
    int? ping,
    Future<void> Function(WidgetTester tester)? then,
  }) {
    for (final dark in const [true, false]) {
      for (final MapEntry(key: size, value: (width, height))
          in _sizes.entries) {
        final file = 'call-privacy-$name-$size-${dark ? 'dark' : 'light'}';
        testWidgets(file, (tester) async {
          final fake = FakeCallEncryption(state);
          final call = await joinCall(
            tester,
            width: width,
            height: height,
            members: members,
            online: {'nadia'},
            dark: dark,
            textScale: textScale,
            client: client,
            connects: connects,
            overrides: [
              ...fakeEncryption(fake),
              userProfileProvider(
                'nadia',
              ).overrideWith((_) async => callProfile('nadia', 'Nadia')),
              myChannelPermissionsProvider('channel-1').overrideWithValue(
                Perm.connect |
                    Perm.speak |
                    Perm.viewChannel |
                    Perm.viewTranscripts,
              ),
              if (ping != null)
                voicePingProvider.overrideWith(
                  (ref) => ListenableState(ValueNotifier<int?>(ping)),
                ),
            ],
          );
          if (connects) await call.emit([callMe, ...others]);
          await pumpFrames(tester, frames: 70);
          await then?.call(tester);
          if (withDetails) {
            final warns = state.listsDiffer.isNotEmpty;
            await tester.pump(checkWordsWait);
            await tester.tap(
              warns
                  ? find.bySemanticsLabel('What to do')
                  : find.byKey(callPrivacyMarkKey),
            );
            await pumpFrames(tester, frames: 30);
            expect(
              find.text(fakeCheckWords.join(' ')),
              warns ? findsNothing : findsOneWidget,
            );
            if (opensRest) {
              await tester.tap(find.text(callNotEncryptedLabel));
              await pumpFrames(tester, frames: 30);
            }
          }
          await writeSnapshot(tester, file);
          expect(tester.takeException(), isNull);
          fake.show(const CallEncryptionState());
          await call.leave();
        });
      }
    }
  }

  void settings(
    String name,
    EncryptionSettingsServer server,
    Widget child, {
    double textScale = 1,
    Future<void> Function(WidgetTester tester)? then,
  }) {
    for (final dark in const [true, false]) {
      for (final MapEntry(key: size, value: (width, _)) in _sizes.entries) {
        final file = 'call-privacy-$name-$size-${dark ? 'dark' : 'light'}';
        testWidgets(file, (tester) async {
          await pumpEncryptionSettings(
            tester,
            server,
            child,
            size: Size(width < 600 ? width : 800, 700),
            dark: dark,
            textScale: textScale,
          );
          await then?.call(tester);
          await writeSnapshot(tester, file);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  const longParticipant = VoiceParticipant(
    identity: 'max',
    name: _longName,
    isLocal: false,
    isSpeaking: false,
    isMuted: false,
    isScreenSharing: false,
  );
  const crowd = [callAlice, longParticipant];
  const two = {'alice', 'max'};

  picture('sign', encryptedCall());
  picture('details', encryptedCall(), withDetails: true);
  picture('details-open', encryptedCall(), withDetails: true, opensRest: true);
  picture(
    'details-large',
    encryptedCall(people: two),
    withDetails: true,
    textScale: 1.3,
    others: crowd,
  );
  picture('warning', encryptedCall(listsDiffer: {'alice'}));
  picture(
    'warning-large',
    encryptedCall(people: two, listsDiffer: {'max'}),
    textScale: 1.3,
    others: crowd,
  );
  picture(
    'warning-details',
    encryptedCall(listsDiffer: {'alice'}),
    withDetails: true,
  );
  picture(
    'warning-details-large',
    encryptedCall(people: two, listsDiffer: {'max'}),
    withDetails: true,
    textScale: 1.3,
    others: crowd,
  );
  picture(
    'waiting',
    encryptedCall(
      phase: CallEncryptionPhase.waitingForKeys,
      waiting: {'alice'},
    ),
    then: (tester) async {
      await tester.pump(callWaitingShownAfter);
      await pumpFrames(tester, frames: 30);
    },
  );
  picture('nobody-heard', encryptedCall(isDeaf: true));
  picture('unheard', encryptedCall(cannotDecrypt: {'alice'}));
  picture(
    'unheard-large',
    encryptedCall(people: two, cannotDecrypt: {'max'}),
    textScale: 1.3,
    others: crowd,
  );
  picture('turned-away', encryptedCall(keptOut: {'nadia'}));
  picture(
    'normal-details',
    const CallEncryptionState(
      channelId: 'channel-1',
      normalBecause: NormalCallReason.space,
    ),
    ping: 30,
    then: (tester) async {
      await tester.tap(find.text('30 ms'));
      await pumpFrames(tester, frames: 30);
    },
  );
  for (final (name, scale) in [('ask', 1.0), ('ask-large', 1.3)]) {
    picture(
      name,
      const CallEncryptionState(
        phase: CallEncryptionPhase.askFirst,
        channelId: 'channel-1',
        normalBecause: NormalCallReason.space,
      ),
      client: voiceApi(status: 409),
      connects: false,
      textScale: scale,
    );
  }
  for (final (name, code) in [
    ('not-here', 'call_is_encrypted'),
    ('full', 'encrypted_call_full'),
  ]) {
    picture(
      name,
      const CallEncryptionState(),
      connects: false,
      client: refusingVoiceApi(code),
    );
  }

  picture(
    'captions',
    encryptedCall(),
    client: transcribingVoiceApi(),
    then: (tester) async {
      await tester.tap(find.bySemanticsLabel('More'));
      await pumpFrames(tester, frames: 30);
      await tester.tap(find.text('Captions'));
      await pumpFrames(tester, frames: 30);
      expect(find.text('Not available in encrypted calls'), findsOneWidget);
    },
  );

  const channel = SettingsSectionCard(
    title: 'Channel',
    children: [ChannelCallEncryptionSection(channelId: 'c1')],
  );
  settings('channel', EncryptionSettingsServer(isChannelOn: true), channel);
  settings(
    'channel-running',
    EncryptionSettingsServer(isRunning: true),
    channel,
  );
  settings(
    'channel-forbidden-large',
    EncryptionSettingsServer(isAllowed: false),
    channel,
    textScale: 1.3,
  );
  const space = SettingsSectionCard(children: [EncryptedCallsRow()]);
  settings('space', EncryptionSettingsServer(), space);
  settings(
    'space-forbidden-large',
    EncryptionSettingsServer(isAllowed: false),
    space,
    textScale: 1.3,
  );
  settings(
    'create',
    EncryptionSettingsServer(),
    Builder(
      builder: (context) => TextButton(
        onPressed: () => showCreateChannelSheet(context, initialKind: 'voice'),
        child: const Text('open'),
      ),
    ),
    then: (tester) async {
      await tester.tap(find.text('open'));
      await pumpFrames(tester, frames: 30);
    },
  );
}

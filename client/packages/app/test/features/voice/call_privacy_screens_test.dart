// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a person in a call sees and hears read of its encryption, and that a normal call shows none of it.
library;

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show NormalCallReason;
import 'package:slimm_app/src/features/voice/providers/call_check_words.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption.dart';
import 'package:slimm_app/src/features/voice/providers/call_encryption_state.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/voice/providers/voice_elsewhere.dart';
import 'package:slimm_app/src/features/voice/providers/voice_health.dart';
import 'package:slimm_app/src/features/voice/providers/voice_ping.dart';
import 'package:slimm_app/src/features/voice/widgets/call_privacy_details.dart';
import 'package:slimm_app/src/features/voice/widgets/call_privacy_mark.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceParticipant;

import '../../support/async_wait.dart';
import '../../support/call_header_fixture.dart';
import '../../support/fake_call_encryption.dart';
import '../../ui_snapshot_fonts.dart' show loadRealFonts;
import 'voice_controller_harness.dart' show voiceApi;

const _desktop = (1400.0, 900.0);
const _phone = (390.0, 844.0);

Override _ping(int ms) => voicePingProvider.overrideWith(
  (ref) => ListenableState(ValueNotifier<int?>(ms)),
);

void main() {
  // The words and the notice's button only fit as they do in the app with its own fonts.
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final members = [
    callProfile('me', 'Me'),
    callProfile('alice', 'Alice'),
    callProfile('bob', 'Bob'),
  ];

  Future<CallFixture> call(
    WidgetTester tester,
    FakeCallEncryption fake, {
    (double, double) size = _desktop,
    http.Client? client,
    bool connects = true,
    bool isDm = false,
    int? ping,
    List<Override> overrides = const [],
  }) async {
    final joined = await joinCall(
      tester,
      width: size.$1,
      height: size.$2,
      members: members,
      online: {},
      client: client,
      connects: connects,
      isDm: isDm,
      overrides: [
        ...fakeEncryption(fake),
        if (ping != null) _ping(ping),
        ...overrides,
      ],
    );
    if (connects) await joined.emit([callMe, callAlice]);
    await tester.pump(checkWordsWait);
    return joined;
  }

  Future<void> openDetails(WidgetTester tester) async {
    await tester.tap(find.byKey(callPrivacyMarkKey));
    await pumpFrames(tester, frames: 30);
  }

  for (final (name, size) in [('phone', _phone), ('desktop', _desktop)]) {
    testWidgets('the lock stands before the count and opens the words, $name', (
      tester,
    ) async {
      final joined = await call(
        tester,
        FakeCallEncryption(encryptedCall()),
        size: size,
      );
      final mark = tester.getRect(find.byKey(callPrivacyMarkKey));
      final count = tester.getRect(find.text('2 in call'));
      expect(mark.right, lessThanOrEqualTo(count.left));
      expect(find.byIcon(AppIcons.callEncrypted), findsOneWidget);
      expect(find.bySemanticsLabel('Encrypted call, details'), findsOneWidget);

      await openDetails(tester);
      expect(find.text(callEncryptedMeaning), findsOneWidget);
      expect(find.text('In this call (2)'), findsOneWidget);
      expect(find.text('You, Alice'), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          'Everybody should have the same words\n${fakeCheckWords.join(', ')}',
        ),
        findsOneWidget,
        reason: 'read in the order everybody reads them',
      );
      final line = tester.getSize(find.text(fakeCheckWords.join(' ')));
      expect(line.height, lessThan(24), reason: 'one line');
      final words = tester.getRect(find.byKey(callCheckWordsKey));
      expect(words.left, greaterThanOrEqualTo(0));
      expect(words.bottom, lessThanOrEqualTo(size.$2));
      expect(
        words.top,
        greaterThan(tester.getRect(find.text('You, Alice')).bottom),
        reason: 'the words are about the people above them',
      );

      expect(find.textContaining('Chat, reactions'), findsNothing);
      await tester.tap(find.text(callNotEncryptedLabel));
      await pumpFrames(tester, frames: 30);
      final rest = tester.getRect(find.textContaining('Chat, reactions'));
      expect(rest.left, words.left, reason: 'everything at one edge');
      expect(rest.bottom, lessThanOrEqualTo(size.$2));
      await joined.leave();
    });
  }

  testWidgets('a normal call has no lock, and says so only in its details', (
    tester,
  ) async {
    final joined = await call(
      tester,
      FakeCallEncryption(
        const CallEncryptionState(
          channelId: 'channel-1',
          normalBecause: NormalCallReason.space,
        ),
      ),
      ping: 30,
    );
    expect(find.byKey(callPrivacyMarkKey), findsNothing);
    expect(find.textContaining('ncrypted'), findsNothing);
    await tester.tap(find.text('30 ms'));
    await pumpFrames(tester, frames: 30);
    expect(find.text('No, this Space does not allow it'), findsOneWidget);
    await joined.leave();
  });

  testWidgets('with the switch of the server off nothing is said anywhere', (
    tester,
  ) async {
    final joined = await joinCall(
      tester,
      width: _desktop.$1,
      height: _desktop.$2,
      members: members,
      online: {},
      overrides: [_ping(30)],
    );
    await joined.emit([callMe, callAlice]);
    expect(find.byKey(callPrivacyMarkKey), findsNothing);
    await tester.tap(find.text('30 ms'));
    await pumpFrames(tester, frames: 30);
    expect(find.text('Connection'), findsOneWidget);
    expect(find.textContaining('ncrypted'), findsNothing);
    await joined.leave();
  });

  for (final (name, size) in [('phone', _phone), ('desktop', _desktop)]) {
    testWidgets('the list warning names who and what to do, $name', (
      tester,
    ) async {
      final joined = await call(
        tester,
        FakeCallEncryption(encryptedCall(listsDiffer: {'alice'})),
        size: size,
      );
      expect(find.text('$callListWarningTitle.'), findsOneWidget);
      expect(
        find.byIcon(AppIcons.callEncrypted),
        findsNothing,
        reason: 'no lock beside a warning that takes its promise back',
      );
      await tester.tap(find.text('What to do'));
      await pumpFrames(tester, frames: 30);
      expect(
        find.text('Ask Alice who they see. Leave if a name is wrong.'),
        findsOneWidget,
      );
      expect(find.text(callEncryptedMeaning), findsNothing);
      expect(find.byKey(callCheckWordsKey), findsNothing);
      await joined.leave();
    });
  }

  testWidgets('a tile and a notice say who cannot be heard', (tester) async {
    final fake = FakeCallEncryption(encryptedCall());
    final joined = await call(tester, fake);
    fake.show(encryptedCall(cannotDecrypt: {'alice'}));
    await pumpFrames(tester, frames: 30);
    expect(find.text("Can't be heard"), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp("Alice.*can't be heard")),
      findsOneWidget,
    );
    expect(
      find.text("You can't hear Alice until they update or rejoin."),
      findsOneWidget,
    );
    await joined.leave();
  });

  testWidgets('captions are still there and say why they cannot be used', (
    tester,
  ) async {
    final joined = await call(
      tester,
      FakeCallEncryption(encryptedCall()),
      client: transcribingVoiceApi(),
      overrides: [
        myChannelPermissionsProvider('channel-1').overrideWithValue(
          Perm.connect | Perm.speak | Perm.viewChannel | Perm.viewTranscripts,
        ),
      ],
    );
    await pumpFrames(tester, frames: 30);
    await tester.tap(find.bySemanticsLabel('More'));
    await pumpFrames(tester, frames: 30);
    await tester.tap(find.text('Captions'));
    await pumpFrames(tester, frames: 30);
    expect(find.text('Not available in encrypted calls'), findsOneWidget);
    expect(find.text('Show captions'), findsNothing);
    await joined.leave();
  });

  testWidgets('somebody turned away is named with what they can do', (
    tester,
  ) async {
    final joined = await call(
      tester,
      FakeCallEncryption(encryptedCall(keptOut: {'bob'})),
    );
    expect(
      find.textContaining("can't join until they update the app."),
      findsOneWidget,
    );
    await joined.leave();
  });

  testWidgets('a long name leaves the advice in sight on a phone', (
    tester,
  ) async {
    const long = VoiceParticipant(
      identity: 'alice',
      name: 'Maximiliana Alexandrowna von Hohenlohe-Langenburg',
      isLocal: false,
      isSpeaking: false,
      isMuted: false,
      isScreenSharing: false,
    );
    final joined = await call(
      tester,
      FakeCallEncryption(encryptedCall(cannotDecrypt: {'alice'})),
      size: _phone,
    );
    await joined.emit([callMe, long]);
    final notice = find.text(
      "You can't hear Maximiliana Alexand… until they update or rejoin.",
    );
    final text = tester.renderObject<RenderParagraph>(notice);
    expect(text.didExceedMaxLines, isFalse);
    await joined.leave();
  });

  testWidgets('a call that stays silent offers to join again', (tester) async {
    final joined = await call(
      tester,
      FakeCallEncryption(encryptedCall(isDeaf: true)),
    );
    expect(find.text("You can't hear anybody here."), findsOneWidget);
    expect(find.text('Join again'), findsOneWidget);
    await joined.leave();
  });

  for (final (code, words, retries) in [
    (
      'call_is_encrypted',
      'This call is encrypted. Update this app to join.',
      0,
    ),
    (
      'encrypted_call_full',
      'This call is full. Encrypted calls hold 50 people.',
      1,
    ),
  ]) {
    testWidgets('a join refused with $code says it in plain words', (
      tester,
    ) async {
      final joined = await call(
        tester,
        FakeCallEncryption(),
        client: refusingVoiceApi(code),
        connects: false,
        overrides: [callEncryptionVersionProvider.overrideWithValue(1)],
      );
      await pumpFrames(tester, frames: 30);
      expect(find.text(words), findsOneWidget);
      expect(find.textContaining('the words of the server'), findsNothing);
      expect(find.text('Try again'), findsNWidgets(retries));
      await joined.leave();
    });
  }

  group('a normal call where they were encrypted', () {
    Future<(CallFixture, FakeCallEncryption, List<http.Request>)> ask(
      WidgetTester tester, {
      bool isDm = false,
      (double, double) size = _desktop,
      String? Function()? elsewhere,
      bool Function()? isAway,
    }) async {
      final requests = <http.Request>[];
      final fake = FakeCallEncryption(
        const CallEncryptionState(
          phase: CallEncryptionPhase.askFirst,
          channelId: 'channel-1',
          normalBecause: NormalCallReason.channel,
        ),
      );
      final joined = await call(
        tester,
        fake,
        client: absentVoiceApi(
          voiceApi(status: 409, onRequest: requests.add),
          isAway ?? () => false,
        ),
        size: size,
        connects: false,
        isDm: isDm,
        overrides: [
          if (elsewhere != null)
            voiceElsewhereCheckProvider.overrideWithValue(
              (_) async => elsewhere(),
            ),
        ],
      );
      await pumpFrames(tester, frames: 30);
      requests.clear();
      return (joined, fake, requests);
    }

    testWidgets('asks before it joins, and joins on yes', (tester) async {
      final (joined, fake, requests) = await ask(tester);
      expect(find.text('This call is not encrypted'), findsOneWidget);
      expect(find.text('The server can hear this call.'), findsOneWidget);
      expect(fake.agreed, isEmpty);
      await tester.tap(find.text('Join anyway'));
      await pumpFrames(tester, frames: 30);
      expect(fake.agreed, ['channel-1']);
      expect(
        requests.where((r) => r.url.path.endsWith('/voice/token')),
        isNotEmpty,
      );
      await joined.leave();
    });

    for (final isDm in [false, true]) {
      testWidgets(
        'a yes to a join given up after it does not count later, ${isDm ? 'direct' : 'channel'}',
        (tester) async {
          String? elsewhere;
          final (joined, fake, requests) = await ask(
            tester,
            isDm: isDm,
            elsewhere: () => elsewhere,
          );
          elsewhere = 'channel-2';
          await tester.tap(find.text('Join anyway'));
          await pumpFrames(tester, frames: 30);
          expect(find.text('Join here'), findsOneWidget);
          await tester.tap(find.text('Cancel'));
          await pumpFrames(tester, frames: 30);
          expect(fake.agreed, isEmpty);
          expect(
            requests.where((r) => r.url.path.endsWith('/voice/token')),
            isEmpty,
          );
          await joined.leave();
        },
      );
    }

    for (final (name, size) in [('phone', _phone), ('desktop', _desktop)]) {
      testWidgets('a yes that meets an absent server says so, $name', (
        tester,
      ) async {
        var away = false;
        final (joined, fake, requests) = await ask(
          tester,
          size: size,
          isAway: () => away,
        );
        away = true;
        await tester.tap(find.text('Join anyway'));
        await pumpFrames(tester, frames: 30);
        expect(find.text('This call is not encrypted'), findsOneWidget);
        final why = find.text(
          "The server can't be reached. You'll join when it's back.",
        );
        final button = find.text('Join anyway');
        final (said, below) = (tester.getRect(why), tester.getRect(button));
        expect(said.bottom, lessThan(below.top));
        expect(said.left, greaterThanOrEqualTo(0));
        expect(said.right, lessThanOrEqualTo(size.$1));
        expect(below.bottom, lessThan(size.$2));

        away = false;
        await tester.pump(const Duration(seconds: 20));
        await pumpFrames(tester, frames: 30);
        expect(fake.agreed, ['channel-1']);
        expect(
          requests.where((r) => r.url.path.endsWith('/voice/token')),
          isNotEmpty,
        );
        await joined.leave();
      });
    }

    testWidgets('Cancel ends the wait for an absent server', (tester) async {
      var away = false;
      final (joined, fake, _) = await ask(tester, isAway: () => away);
      away = true;
      await tester.tap(find.text('Join anyway'));
      await pumpFrames(tester, frames: 30);
      await tester.tap(find.text('Cancel'));
      away = false;
      await tester.pump(const Duration(minutes: 3));
      await pumpFrames(tester, frames: 30);
      expect(fake.agreed, isEmpty);
      expect(find.text('This call is not encrypted'), findsNothing);
      await joined.leave();
    });

    testWidgets('Cancel joins nothing', (tester) async {
      final (joined, fake, requests) = await ask(tester);
      await tester.tap(find.text('Cancel'));
      await pumpFrames(tester, frames: 30);
      expect(find.text('This call is not encrypted'), findsNothing);
      expect(fake.agreed, isEmpty);
      expect(
        requests.where((r) => r.url.path.endsWith('/voice/token')),
        isEmpty,
      );
      await joined.leave();
    });
  });
}

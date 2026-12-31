// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space's switch for raised hands: the settings row and its search entry, what an app shows
/// of hands while it is off, and a server from before it.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index_gates.dart';
import 'package:slimm_app/src/features/settings/screens/admin/in_calls_card.dart';
import 'package:slimm_app/src/features/settings/screens/space_settings_screen.dart';
import 'package:slimm_app/src/features/voice/providers/raised_hands.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/raised_hands_list.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_shortcuts_section.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import 'raised_hand_rig.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

const _label = 'Raised hands';

/// A server whose switch is [on]; null is one from before it.
class _Space {
  _Space(this.on, {this.soundboard});

  bool? on;

  /// Null on a server that cannot switch the soundboard.
  final bool? soundboard;
  bool refuses = false;
  final patches = <Object?>[];

  late final override = mockApiOverride((request) async {
    if (request.method == 'PATCH') {
      if (refuses) return _json({'error': 'no'}, 503);
      final sent = jsonDecode(request.body) as Map<String, Object?>;
      patches.add(sent);
      on = sent['raised_hands_enabled']! as bool;
    }
    return switch (request.url.path) {
      '/version' => _json({
        'name': 'slim-m',
        'version': '0.0.0',
        'protocol': 1,
        // A server lists hands only while they are on.
        'capabilities': [if (on ?? true) 'raised_hands'],
        'raised_hands_enabled': ?on,
        'soundboard_enabled': ?soundboard,
      }),
      _ => _json({'join_policy': 'invite', 'raised_hands_enabled': ?on}),
    };
  });
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json'},
);

Future<ProviderContainer> _container(_Space space) async {
  final container = ProviderContainer(
    overrides: [
      space.override,
      channelByIdProvider.overrideWith((ref, id) => Stream.value(null)),
    ],
  );
  addTearDown(container.dispose);
  container.listen(serverInfoProvider, (_, _) {});
  container.listen(handsOfferedProvider(handCall), (_, _) {});
  container.listen(spaceSearchEntriesProvider, (_, _) {});
  await pumpEventQueue();
  return container;
}

void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'slimm.voice.call_keybinds_enabled': true,
    }),
  );

  for (final (on, offered, switchable) in const [
    (true, true, true),
    (false, false, true),
    (null, true, false),
  ]) {
    test('switch $on: a call has hands $offered, settings search finds the '
        'switch $switchable', () async {
      final container = await _container(_Space(on));
      expect(container.read(handsOfferedProvider(handCall)), offered);
      final found = [
        for (final entry in container.read(spaceSearchEntriesProvider))
          if (entry.keywords.contains('raise hand')) entry,
      ];
      expect([for (final e in found) e.label], switchable ? [_label] : isEmpty);
    });
  }

  test('the search entry names the hand in the words people type', () {
    final entry = spaceSettingsIndex.singleWhere((e) => e.label == _label);
    expect(entry.pane, 'space-voice');
    expect(entry.keywords, containsAll(['hand', 'raise hand']));
    expect(entry.description!.split(' '), hasLength(lessThanOrEqualTo(12)));
  });

  group('the settings row', () {
    Future<void> pump(WidgetTester tester, _Space space) async {
      await pumpInApp(
        tester,
        const InCallsCard(),
        overrides: [
          sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
          space.override,
        ],
        settle: false,
      );
      await pumpFrames(tester);
    }

    testWidgets('switches hands off and on', (tester) async {
      final space = _Space(true);
      await pump(tester, space);
      for (final on in [false, true]) {
        await tester.tap(find.bySemanticsLabel(_label).last);
        await pumpFrames(tester);
        expect(space.patches.last, {'raised_hands_enabled': on});
      }
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('says what off does, for hands and for the soundboard', (
      tester,
    ) async {
      await pump(tester, _Space(true, soundboard: true));
      expect(
        find.text('When off, raised hands go down and nobody can raise one.'),
        findsOneWidget,
      );
      expect(
        find.text('When off, the clips stay but nobody can play them.'),
        findsOneWidget,
      );
    });

    testWidgets('says so when the server did not take it', (tester) async {
      final space = _Space(true)..refuses = true;
      await pump(tester, space);
      await tester.tap(find.bySemanticsLabel(_label).last);
      await pumpFrames(tester);
      expect(find.textContaining('Could not change raised'), findsOneWidget);
      expect(space.on, isTrue);
    });

    testWidgets('stands on the voice page of Space settings', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionProvider.overrideWithValue(
              api.SessionStore(tokens: _tokens),
            ),
            keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
            myPermissionsProvider.overrideWithValue(Perm.manageServer),
            myVisibleChannelsProvider.overrideWith((ref) async => const []),
            _Space(true).override,
          ],
          child: MaterialApp(
            theme: buildTheme(Brightness.dark, AppTokens.dark),
            home: const SpaceSettingsScreen(initialPaneId: 'space-voice'),
          ),
        ),
      );
      await pumpFrames(tester);
      expect(find.text(_label), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('is absent on a server from before it', (tester) async {
      await pump(tester, _Space(null));
      expect(find.text(_label), findsNothing);
      expect(find.text('Strong noise removal'), findsOneWidget);
    });
  });

  for (final on in [true, false]) {
    testWidgets('switch $on: the shortcut list and the list of raised hands', (
      tester,
    ) async {
      final rig = HandRig();
      final container = await pumpInApp(
        tester,
        const SingleChildScrollView(
          child: Column(
            children: [
              RaisedHandsChip(channelId: handCall),
              VoiceShortcutsSection(inBrowser: true),
            ],
          ),
        ),
        overrides: [
          ...rig.overrides,
          raisedHandsEnabledProvider.overrideWithValue(on),
        ],
        settle: false,
      );
      container.read(voiceControllerProvider);
      rig.others([handPerson('Ada', hand: 1)]);
      await pumpFrames(tester);
      expect(find.text('Mute shortcut'), findsOneWidget);
      final shown = on ? findsOneWidget : findsNothing;
      expect(find.text('Raise hand shortcut'), shown);
      expect(find.byKey(raisedHandsChipKey), shown);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });
  }
}

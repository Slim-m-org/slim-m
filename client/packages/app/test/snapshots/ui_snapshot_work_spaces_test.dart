// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Raised hands in the call shell, the soundboard switch and what a Space is
/// for, at phone and desktop width in both themes. PNGs are written only under
/// SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:convert';

import 'package:flutter/material.dart' show Brightness;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/voice/providers/hand_news.dart';
import 'package:slimm_app/src/features/voice/providers/own_hand.dart';
import 'package:slimm_app/src/features/voice/providers/call_dock_hint.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/raised_hands_list.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/providers.dart'
    show apiProvider, sessionProvider;
import 'package:slimm_design_system/design_system.dart' show AppIcons;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../features/admin_setup/admin_setup_harness.dart';
import '../features/voice/voice_snapshot_fixtures.dart'
    show SnapshotVoiceController;
import '../ui_snapshot_support.dart';

const _themes = ['dark', 'light'];

const _others = [
  ('user-ada', 'Ada'),
  ('user-bob', 'Bob'),
  ('u-cleo', 'Cleo'),
  ('u-dev', 'Dev'),
  ('u-eli', 'Eli'),
  ('u-fay', 'Fay'),
  ('u-gus', 'Gus'),
  ('u-hana', 'Hana'),
  ('u-ivo', 'Ivo'),
  ('u-jun', 'Jun'),
  ('u-kai', 'Kai'),
];

/// [hands] is who has a hand up, first raised first.
VoiceState _call(
  int people, {
  List<String> hands = const [],
  bool canPublish = true,
}) {
  VoiceParticipant person(String id, String name, {bool local = false}) =>
      VoiceParticipant(
        identity: id,
        name: name,
        isLocal: local,
        isSpeaking: id == 'user-ada',
        isMuted: id == 'user-bob' || (local && !canPublish),
        isScreenSharing: false,
        handRaisedAt: hands.contains(id) ? 1000 + hands.indexOf(id) : null,
      );
  return VoiceState(
    channelId: 'c-main',
    state: VoiceSessionState.connected,
    canPublish: canPublish,
    microphoneEnabled: canPublish,
    connectedAt: DateTime.now().subtract(const Duration(minutes: 7)),
    participants: [
      person('user-nick', 'Nick', local: true),
      for (final (id, name) in _others.take(people - 1)) person(id, name),
    ],
  );
}

/// A call where everybody else has a hand up.
VoiceState _full(int hands) => _call(1).copyWith(
  participants: [
    ..._call(1).participants,
    for (var i = 1; i <= hands; i++)
      VoiceParticipant(
        identity: 'p-$i',
        name: 'Person $i',
        isLocal: false,
        isSpeaking: false,
        isMuted: true,
        isScreenSharing: false,
        handRaisedAt: 1000 + i,
      ),
  ],
);

/// Everything, or everything but speaking for a listener.
Override _rights({bool canSpeak = true}) => myChannelPermissionsProvider
    .overrideWith((ref, _) => canSpeak ? -1 & ~Perm.administrator : _listener);

const _listener = Perm.viewChannel | Perm.connect;

Override _api() => apiProvider.overrideWith((ref) {
  final stored = <String, Object?>{
    'name': 'Lamplight',
    'join_policy': 'invite',
    'totp_policy': 'optional',
  };
  http.Response json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
  final client = testApi((request) async {
    switch (request.url.path) {
      case '/version':
        return json({
          'name': 'slim-m',
          'version': '0.0.0',
          'protocol': 1,
          'space_name': 'Lamplight',
          'voice_enabled': true,
          'capabilities': ['raised_hands'],
          'soundboard_enabled': stored['soundboard_enabled'] ?? true,
          'raised_hands_enabled': stored['raised_hands_enabled'] ?? true,
        });
      case '/space/settings':
        if (request.method == 'PATCH') {
          stored.addAll(jsonDecode(request.body) as Map<String, Object?>);
        }
        return json(stored);
      case '/space/screen-share':
        return json({'max_height': 2160});
      case '/space/video-limits':
        return json({'codec': 'auto', 'max_bitrate_kbps': 0});
      case '/space/afk':
        return json({'timeout_minutes': 0, 'action': 'disconnect'});
      case '/soundboard':
        return json([
          for (final (i, name) in ['Air horn', 'Rimshot'].indexed)
            {
              'id': 'clip-$i',
              'name': name,
              'duration_ms': 1500 + 400 * i,
              'created_at': 1,
            },
        ]);
    }
    return fixtureResponse(request);
  }, session: ref.watch(sessionProvider));
  ref.onDispose(client.close);
  return client;
});

const _notices = <String, (OwnHand, HandNews)>{
  'lowering': ((lowering: true, failure: null), HandNews()),
  'failed': (
    (
      lowering: false,
      failure: 'Could not raise your hand. Join the call to raise a hand.',
    ),
    HandNews(),
  ),
  'news': (
    (lowering: false, failure: null),
    HandNews(people: [(id: 'user-bob', name: 'Bob')], serial: 1),
  ),
};

class _Own extends OwnHandController {
  _Own(this.hand);

  final OwnHand hand;

  @override
  OwnHand build() => hand;
}

class _News extends HandNewsNotifier {
  _News(this.news);

  final HandNews news;

  @override
  HandNews build() => news;
}

void main() {
  setUpAll(loadRealFonts);
  setUp(
    () => SharedPreferences.setMockInitialValues({
      micCueSeenKey: '',
      shareHintSeenKey: true,
    }),
  );

  final calls = <String, (VoiceState, List<String>)>{
    'down': (_call(3), phoneAndDesktop),
    '1': (_call(1, hands: ['user-nick']), phoneAndDesktop),
    '3': (_call(3, hands: ['user-bob', 'user-nick']), phoneAndDesktop),
    '12': (_call(12, hands: ['u-hana', 'user-nick']), phoneAndDesktop),
    'listener': (
      _call(5, hands: ['u-dev', 'user-nick'], canPublish: false),
      phoneAndDesktop,
    ),
  };
  for (final MapEntry(key: name, value: (call, viewports)) in calls.entries) {
    for (final viewport in viewports) {
      testWidgets('raised hands, $name, $viewport', (tester) async {
        await renderSurfaceThemes(
          tester,
          '/channels/c-main',
          viewport,
          _themes,
          (t) => 'hands-$name-$viewport-$t',
          knownTransient: true,
          overrides: [
            _api(),
            _rights(canSpeak: call.canPublish),
            voiceControllerProvider.overrideWith(
              (ref) => SnapshotVoiceController(ref, call),
            ),
          ],
        );
      });
    }
  }

  for (final part in ['top', 'end']) {
    testWidgets('twenty raised hands on a phone, $part', (tester) async {
      await renderSurfaceThemes(
        tester,
        '/channels/c-main',
        'phone-portrait',
        _themes,
        (t) => 'hands-list-20-$part-phone-portrait-$t',
        knownTransient: true,
        overrides: [
          _api(),
          _rights(),
          voiceControllerProvider.overrideWith(
            (ref) => SnapshotVoiceController(ref, _full(20)),
          ),
        ],
        afterSettle: (tester) async {
          await tester.tap(find.byKey(raisedHandsChipKey));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          if (part == 'top') return;
          await tester.ensureVisible(find.text('Lower all hands'));
          await tester.pump(const Duration(milliseconds: 400));
        },
      );
    });
  }

  for (final viewport in phoneAndDesktop) {
    for (final theme in _themes) {
      testWidgets('the raised hands in order, $viewport, $theme', (
        tester,
      ) async {
        await renderSurface(
          tester,
          '/channels/c-main',
          viewport,
          theme,
          'hands-list-$viewport-$theme',
          knownTransient: true,
          overrides: [
            _api(),
            _rights(),
            voiceControllerProvider.overrideWith(
              (ref) => SnapshotVoiceController(
                ref,
                _call(12, hands: ['u-hana', 'user-ada', 'user-nick', 'u-jun']),
              ),
            ),
          ],
          afterSettle: (tester) async {
            await tester.tap(find.byKey(raisedHandsChipKey));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            expect(find.text('Lower all hands'), findsOneWidget);
          },
        );
      });
    }

    for (final MapEntry(key: name, value: (own, news)) in _notices.entries) {
      testWidgets('the notice $name, $viewport', (tester) async {
        await renderSurfaceThemes(
          tester,
          '/channels/c-main',
          viewport,
          _themes,
          (t) => 'hands-notice-$name-$viewport-$t',
          knownTransient: true,
          overrides: [
            _api(),
            _rights(),
            ownHandProvider.overrideWith(() => _Own(own)),
            handNewsProvider.overrideWith(() => _News(news)),
            voiceControllerProvider.overrideWith(
              (ref) => SnapshotVoiceController(
                ref,
                _call(3, hands: ['user-bob', 'user-nick']),
              ),
            ),
          ],
        );
      });
    }

    testWidgets('more menu with the hand, $viewport', (tester) async {
      await renderSurface(
        tester,
        '/channels/c-main',
        viewport,
        'dark',
        'hands-more-$viewport-dark',
        knownTransient: true,
        overrides: [
          _api(),
          _rights(),
          voiceControllerProvider.overrideWith(
            (ref) => SnapshotVoiceController(ref, _call(3)),
          ),
        ],
        afterSettle: (tester) async {
          await tester.tap(find.byIcon(AppIcons.moreHorizontal).last);
          expect(tester.takeException(), isNull);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
        },
      );
    });

    for (final (name, call) in [
      ('out', _call(3)),
      ('out-up', _call(3, hands: ['user-nick'])),
    ]) {
      testWidgets('the hand taken out of the bar, $name, $viewport', (
        tester,
      ) async {
        await renderSurfaceThemes(
          tester,
          '/channels/c-main',
          viewport,
          _themes,
          (t) => 'hands-$name-$viewport-$t',
          knownTransient: true,
          overrides: [
            _api(),
            _rights(),
            voiceControllerProvider.overrideWith(
              (ref) => SnapshotVoiceController(ref, call),
            ),
          ],
          afterSettle: (tester) async {
            final bar = tester.element(find.byIcon(AppIcons.moreHorizontal));
            await ProviderScope.containerOf(bar, listen: false)
                .read(voiceSettingsControllerProvider.notifier)
                .setDockPinned(dockHandId, false);
            await tester.pump();
          },
        );
      });
    }

    testWidgets('raised hands switch, $viewport', (tester) async {
      await renderSurfaceThemes(
        tester,
        '/settings/space?pane=space-voice',
        viewport,
        _themes,
        (t) => 'hands-switch-$viewport-$t',
        overrides: [_api()],
      );
    });

    for (final theme in _themes) {
      testWidgets('the list of dock controls, $viewport, $theme', (
        tester,
      ) async {
        await renderSurface(
          tester,
          '/channels/c-main',
          viewport,
          theme,
          'hands-pins-$viewport-$theme',
          knownTransient: true,
          overrides: [
            _api(),
            _rights(),
            voiceControllerProvider.overrideWith(
              (ref) => SnapshotVoiceController(ref, _call(3)),
            ),
          ],
          afterSettle: (tester) async {
            await tester.tap(find.byIcon(AppIcons.moreHorizontal).last);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            final pins = find.text('Show in dock');
            if (pins.evaluate().isEmpty) return;
            await tester.tap(pins);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
          },
        );
      });
    }

    testWidgets('soundboard switch, $viewport', (tester) async {
      await renderSurfaceThemes(
        tester,
        '/settings/space?pane=soundboard',
        viewport,
        _themes,
        (t) => 'soundboard-switch-$viewport-$t',
        overrides: [_api()],
      );
    });
  }

  for (final (viewport, size) in const [
    ('phone', Size(390, 844)),
    ('desktop', Size(1280, 800)),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets('setup asks what for, $viewport, ${brightness.name}', (
        tester,
      ) async {
        final rig = await pumpAdminSetup(
          tester,
          size: size,
          brightness: brightness,
          open: false,
          setup: SetupFacts(spaceName: 'slim-m', soundboardEnabled: true),
        );
        await writeSnapshot(
          tester,
          'purpose-setup-1-name-$viewport-${brightness.name}',
        );
        await tester.enterText(
          find.bySemanticsLabel('Space name'),
          'Lamplight',
        );
        await tester.tap(find.text('Continue'));
        await settleSetup(tester);
        await writeSnapshot(
          tester,
          'purpose-setup-2-open-$viewport-${brightness.name}',
        );
        await tester.tap(find.text('Work'));
        await settleSetup(tester);
        await writeSnapshot(
          tester,
          'purpose-setup-3-work-$viewport-${brightness.name}',
        );
        await tester.tap(find.text('Continue'));
        await settleSetup(tester);
        expect(find.text('What is this Space for?'), findsNothing);
        expect(rig.lastBody('PATCH', '/space/settings'), {
          'soundboard_enabled': false,
        });
      });
    }
  }
}

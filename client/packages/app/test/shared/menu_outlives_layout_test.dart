// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A phone menu held open while the window widens past the compact breakpoint:
/// the row or button that opened it is gone, and every item must still work.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/popout_window.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/canvas/providers/canvas_open.dart';
import 'package:slimm_design_system/design_system.dart';

import '../support/dead_voice_session.dart';
import '../support/fake_voice.dart';
import '../ui_snapshot_fixture.dart';

typedef _App = ({GoRouter router, ProviderContainer container});

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

/// Opens a menu on a phone, widens the window under it, presses [item].
void _widenThenPress(
  String item, {
  Finder Function()? opener,
  Offset? pressAt,
  required void Function(_App app) expectDone,
  bool tapOpens = false,
  String route = '/channels',
  double phoneWidth = 390,
  List<Override> overrides = const [],
}) {
  testWidgets('"$item" still works after the window widens', (tester) async {
    tester.view.physicalSize = Size(phoneWidth, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fixture = await fixtureContainer(extraOverrides: overrides);
    final router = fixtureRouter(route);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: AppPointerInput(
          initial: AppPointerKind.touch,
          child: MaterialApp.router(
            theme: buildTheme(Brightness.dark, AppTokens.dark),
            routerConfig: router,
            builder: appChromeBuilder,
          ),
        ),
      ),
    );
    await _frames(tester);
    if (pressAt != null) {
      await tester.longPressAt(pressAt);
    } else {
      await (tapOpens ? tester.tap(opener!()) : tester.longPress(opener!()));
    }
    await _frames(tester);
    tester.view.physicalSize = const Size(900, 844);
    await _frames(tester);

    await tester.tap(find.text(item));
    await _frames(tester);

    expect(tester.takeException(), isNull);
    expectDone((router: router, container: fixture.container));
    fixture.container.dispose();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await fixture.db.close();
  });
}

String _location(_App app) => app.router.state.uri.toString();

void main() {
  Finder voiceRow() => find.text('main');
  _widenThenPress(
    'Open canvas',
    opener: voiceRow,
    expectDone: (app) {
      expect(app.container.read(canvasOpenProvider), 'c-main');
      expect(_location(app), startsWith('/channels/c-main'));
    },
  );
  _widenThenPress(
    'View details',
    opener: voiceRow,
    expectDone: (app) => expect(_location(app), startsWith('/channels/c-main')),
  );
  _widenThenPress(
    'Open chat',
    opener: voiceRow,
    expectDone: (app) => expect(_location(app), startsWith('/channels/c-main')),
  );
  _widenThenPress(
    'Delete channel...',
    opener: voiceRow,
    expectDone: (_) => expect(find.text('Delete "main"?'), findsOneWidget),
  );
  _widenThenPress(
    'Move to category...',
    opener: voiceRow,
    expectDone: (_) => expect(find.text('Text'), findsNWidgets(2)),
  );

  Finder spaceMenu() => find.bySemanticsLabel('Space menu');
  _widenThenPress(
    'Saved messages',
    opener: spaceMenu,
    tapOpens: true,
    expectDone: (_) => expect(
      find.text('The rail rows line up again at every width.'),
      findsOneWidget,
    ),
  );
  _widenThenPress(
    'Unreads',
    opener: spaceMenu,
    tapOpens: true,
    expectDone: (app) => expect(_location(app), '/unreads'),
  );
  _widenThenPress(
    'Collapse category',
    opener: () => find.text('Voice'),
    expectDone: (_) => expect(voiceRow(), findsNothing),
  );

  _widenThenPress(
    'Create channel',
    // The blank band under the last row has no words to find it by.
    pressAt: const Offset(195, 700),
    expectDone: (_) => expect(find.text('Channel name'), findsWidgets),
  );
  _widenThenPress(
    'Pinned messages',
    route: '/channels/c-general',
    phoneWidth: 320,
    opener: () => find.bySemanticsLabel('Conversation actions'),
    tapOpens: true,
    expectDone: (_) => expect(find.text('Pinned messages'), findsOneWidget),
  );

  _widenThenPress(
    'View profile',
    opener: () => find.text('Grace'),
    overrides: [
      _graceProfile,
      voiceRosterProvider('c-main').overrideWith(
        (ref) => Stream.value(const [
          api.VoiceRosterParticipant(userId: 'grace', displayName: 'Grace'),
        ]),
      ),
    ],
    expectDone: (_) =>
        expect(find.textContaining('gracehopper'), findsOneWidget),
  );
  for (final (item, check) in <(String, void Function(_App))>[
    (
      'Camera full screen',
      (_) => expect(find.bySemanticsLabel('Exit full screen'), findsOneWidget),
    ),
    (
      'Pop out camera',
      (app) => expect(app.container.read(popOutFeedsProvider), isNotEmpty),
    ),
  ]) {
    _widenThenPress(
      item,
      opener: () => find.text('Grace'),
      overrides: [
        _graceProfile,
        popOutSupportedProvider.overrideWithValue(true),
        voiceControllerProvider.overrideWith(
          (ref) => FakeVoiceController(
            ref,
            session: _CameraSession(),
            initial: const VoiceState(
              state: VoiceSessionState.connected,
              channelId: 'c-main',
              participants: [
                VoiceParticipant(
                  identity: 'grace',
                  name: 'Grace',
                  isSpeaking: false,
                  isMuted: false,
                  isLocal: false,
                  isScreenSharing: false,
                  isCameraOn: true,
                ),
              ],
            ),
          ),
        ),
      ],
      expectDone: check,
    );
  }
}

class _CameraSession extends DeadVoiceSession {
  @override
  Widget cameraViewFor(String identity) => const SizedBox.expand();
}

final _graceProfile = userProfileProvider('grace').overrideWith(
  (ref) async => const api.UserProfile(
    id: 'grace',
    username: 'gracehopper',
    displayName: 'Grace',
    createdAt: 0,
  ),
);

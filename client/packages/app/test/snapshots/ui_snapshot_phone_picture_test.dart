// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every phone surface that can stand over a theme's picture, with a status
/// bar and a home indicator, in picture themes and plain ones. PNGs are
/// written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_open.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_text_tab.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_strip_indicator.dart';

import '../features/voice/voice_snapshot_fixtures.dart';
import '../support/auto_watch_prefs.dart';
import '../support/phone_theme_rig.dart';
import '../ui_snapshot_support.dart';
import 'ui_snapshot_themes_fixture.dart';

const _themes = ['low-orbit', 'heather', 'fig', 'porcelain'];

final _inCall = voiceControllerProvider.overrideWith(
  (ref) => SnapshotVoiceController(ref, connectedCallState),
);

typedef _Surface = ({
  String route,
  List<Override> overrides,
  void Function(ProviderContainer container)? open,
});

final _surfaces = <String, _Surface>{
  'channel': (route: '/channels/c-general', overrides: [], open: null),
  'empty': (route: '/channels/c-empty', overrides: [], open: null),
  'list': (route: '/channels', overrides: [], open: null),
  'dm': (route: '/channels/c-dm-ada', overrides: [], open: null),
  'thread': (route: '/thread/c-thread', overrides: [], open: null),
  'voice': (route: '/channels/c-main', overrides: [], open: null),
  'call': (route: '/channels/c-main', overrides: [_inCall], open: null),
  'call-chat': (
    route: '/channels/c-main',
    overrides: [_inCall],
    open: (c) => c.read(voiceChatPaneVisibleProvider.notifier).state = true,
  ),
  'call-elsewhere': (
    route: '/channels/c-general',
    overrides: [_inCall],
    open: null,
  ),
  'canvas': (
    route: '/channels/c-general',
    overrides: [],
    open: (c) => c.read(canvasOpenProvider.notifier).state = 'c-general',
  ),
  'settings': (route: '/settings', overrides: [], open: null),
};

void main() {
  setUpAll(loadRealFonts);
  setUp(autoWatchPrefs);

  for (final MapEntry(key: name, value: surface) in _surfaces.entries) {
    for (final theme in _themes) {
      testWidgets('$name in $theme', (tester) async {
        await onPhone(tester, officialSlot(theme), surface.route, (rig) async {
          if (surface.open case final open?) {
            open(rig.container);
            await settlePhone(tester);
          }
          if (name == 'call-elsewhere') {
            expect(find.byKey(voiceStripKey), findsOneWidget);
          }
          await writeSnapshot(tester, 'phone-$name-$theme');
          expect(tester.takeException(), isNull);
        }, overrides: surface.overrides);
      });
    }
  }
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every step of bringing a group here with the bot of a host, and what the
/// owner settles with that host, on a phone and a desktop window, light and
/// dark. The overflow assertion runs everywhere; the PNGs are written only
/// under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/admin_setup/screens/space_from_page.dart';
import 'package:slimm_app/src/features/auth/screens/reset_password_sheet.dart';
import 'package:slimm_app/src/features/auth/widgets/lost_password_sheet.dart';
import 'package:slimm_app/src/features/host/screens/hosting_screen.dart';
import 'package:slimm_app/src/features/host/widgets/host_note_host.dart';
import 'package:slimm_app/src/features/move_server/screens/move_server_screen.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../features/move_server/move_server_harness.dart';
import '../support/made_up_host.dart';
import '../ui_snapshot_support.dart';

const _ours = {'bot_name': 'slim-m importer', 'bot_of_host': true};
const _phone = Size(390, 1100);
const _desktop = Size(1280, 900);

const _invite = {
  'code': 'abc234',
  'max_uses': null,
  'uses': 0,
  'expires_at': 9,
  'created_at': 1,
  'revoked': false,
  'usable': true,
};

typedef _Shot = ({
  void Function(MoveWorld world) arrange,
  String? tap,
  Widget pane,
  bool isPhoneApp,
});

_Shot _shot(
  void Function(MoveWorld world) arrange, {
  String? tap,
  Widget pane = const MoveServerPane(),
  bool isPhoneApp = false,
}) => (arrange: arrange, tap: tap, pane: pane, isPhoneApp: isPhoneApp);

void Function(MoveWorld world) _host(
  String state, [
  Map<String, dynamic> more = const {},
]) => (world) {
  world
    ..host = exampleHost(state, more)
    ..capabilities = const ['slack_import', 'discord_claim_codes'];
};

void Function(MoveWorld world) _copy(String state, String import) => (world) {
  _host(state)(world);
  world
    ..import = importJson(import, _ours)
    ..copied = import == 'done' ? copiedJson() : null
    ..onWriteAnswer = (call) =>
        call == 'POST /invites' ? jsonHttpResponse(_invite) : null;
};

void _noRoom(MoveWorld world) {
  _host('counted')(world);
  (world.host!['move'] as Map<String, dynamic>)['free_bytes'] = 10;
}

final _shots = <String, _Shot>{
  '0-question': _shot(
    _host('nothing'),
    pane: const SizedBox(height: 800, child: SpaceFromPage(step: 0, steps: 2)),
  ),
  '1-from': _shot(_host('nothing')),
  '2-permission': _shot(_host('nothing'), tap: 'Discord'),
  '2-link-first': _shot(_host('link_first')),
  '2-asked': _shot(_host('asked')),
  '2-refused': _shot(_host('refused')),
  '2-turned-back': _shot(
    _host('nothing', {
      'trip': {'for': 'bring', 'said': 'no_rights'},
    }),
  ),
  '3-counting': _shot(_host('counting')),
  '3-start': _shot(_host('counted')),
  '3-no-room': _shot(_noRoom),
  '3-no-room-phone-app': _shot(_noRoom, isPhoneApp: true),
  '4-begins': _shot(_host('copying')),
  '4-copying': _shot(_copy('copying', 'running')),
  '4-trouble': _shot(_copy('trouble', 'paused')),
  '5-here': _shot(_copy('done_bot_leaves', 'done')),
  '6-post': _shot((world) {
    _copy('done', 'done')(world);
    world.host!['post'] = null;
  }, tap: 'Tell your group'),
  '6-tell': _shot(_copy('done', 'done'), tap: 'Tell your group'),
  '6-post-failed': _shot((world) {
    _copy('done', 'done')(world);
    world.host!['post'] = {'state': 'unsure', 'url': null};
    world.host!['trip'] = {'for': 'post', 'said': 'ok'};
  }),
  '3-start-again': _shot((world) {
    _host('counted')(world);
    world.copied = copiedJson(name: 'Harbour Hikers');
  }),
  'away': _shot(_host('asked', {'is_away': true})),
  'hosting': _shot(_host('nothing'), pane: const HostingPane()),
  'hosting-person': _shot(
    _host('nothing', {
      'came': {'name': 'maya'},
    }),
    pane: const HostingPane(),
  ),
  'hosting-connected': _shot(
    _host('done', {
      'notes': ['closing'],
    }),
    pane: const HostingPane(),
  ),
  'hosting-phone-app': _shot(
    _host('done'),
    pane: const HostingPane(),
    isPhoneApp: true,
  ),
  'reset-asked': _shot(
    _host('done', {
      'reset': {'asked_at': 1, 'open_at': 2},
    }),
    pane: const SizedBox(
      height: 500,
      child: HostNoteHost(child: Text('The Space')),
    ),
  ),
  'new-password': _shot(
    _host('nothing'),
    tap: 'Open the link',
    pane: Builder(
      builder: (context) => TextButton(
        onPressed: () => showResetPasswordSheet(
          context,
          Uri.parse('https://chat.example'),
          code: 'one-two',
        ),
        child: const Text('Open the link'),
      ),
    ),
  ),
  'lost-password': _shot(
    _host('nothing'),
    tap: 'Forgot password?',
    pane: Builder(
      builder: (context) => TextButton(
        onPressed: () => showLostPasswordSheet(context),
        child: const Text('Forgot password?'),
      ),
    ),
  ),
};

void main() {
  setUpAll(loadRealFonts);

  for (final MapEntry(key: name, value: shot) in _shots.entries) {
    for (final size in [_phone, _desktop]) {
      for (final brightness in Brightness.values) {
        final width = size.width.round();
        testWidgets('$name, $width, ${brightness.name}', (tester) async {
          await pumpMoveServer(
            tester,
            shot.arrange,
            size: size,
            brightness: brightness,
            pane: shot.pane,
            isPhoneApp: shot.isPhoneApp,
          );
          if (shot.tap case final label?) {
            await tester.tap(find.text(label));
            await settle(tester);
          }
          expect(tester.takeException(), isNull);
          await writeSnapshot(
            tester,
            'start_${name}_${width}_${brightness.name}',
          );
        });
      }
    }
  }
}

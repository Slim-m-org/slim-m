// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The whole app of an owner while their server is copied: nothing overflows
/// with the line above the channels, and home and news say the same.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/admin_setup/providers/admin_setup_controller.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart'
    show channelRailExpandedProvider;
import 'package:slimm_app/src/features/move_server/providers/import_offer.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_news.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/routing/space_panes.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';
import '../admin_setup/admin_setup_harness.dart' show SetupFacts;
import 'move_server_harness.dart' show hostJson, importJson, progressJson;

/// Stands still, so that no timer outlives a picture.
class _Told extends LatestImport {
  _Told(this._overview);

  final api.DiscordImportOverview _overview;

  @override
  Future<api.DiscordImportOverview?> build() async => _overview;
}

/// Nothing is copied yet, and the host's page waits for the owner.
api.DiscordImportOverview _toBring(String state) =>
    api.DiscordImportOverview.fromJson({
      'names_shown': true,
      'import': null,
      'host_move': hostJson(state),
    });

api.DiscordImportOverview _copy(
  String state, [
  Map<String, dynamic> more = const {},
  Map<String, dynamic>? host,
]) {
  final import = importJson(state, {
    'bot_name': 'Harbour Pilot',
    'bot_of_host': true,
    'progress': {...progressJson, 'messages': 1800},
    if (state == 'done') ...{
      'finished_at': DateTime.now().millisecondsSinceEpoch,
      'report': {
        'channels': 14,
        'messages': 4000,
        'people': 23,
        'seconds': 840,
        'differences': <Object>[],
      },
    },
    ...more,
  });
  return api.DiscordImportOverview.fromJson({
    'names_shown': true,
    'import': import,
    'last_copy': state == 'done' ? import : null,
    'host_move': host,
  });
}

List<Override> _owning(api.DiscordImportOverview overview) => [
  roleLadderProvider.overrideWithValue(
    const RoleLadder(permissions: 0, isOwner: true),
  ),
  latestImportOverviewProvider.overrideWith(() => _Told(overview)),
  discordImportProvider.overrideWith((ref) async => overview),
  if (overview.import == null) spaceIsNewProvider.overrideWithValue(true),
  spaceSetupProvider.overrideWith(
    (ref) async => api.SpaceSetup.fromJson(SetupFacts().json()),
  ),
];

/// One line high, which is what leaves the channels their room.
void _isThin(WidgetTester tester, String line) => expect(
  tester.getSize(find.text(line)).height,
  lessThan(2 * AppText.ui.fontSize!),
);

const _line = 'Copying from Discord, 41%';
const _needsYou = 'Copy needs you, 41%';
const _gone =
    'The bot is no longer in Harbour. Add it again to continue the copy.';
const _changed =
    'Harbour has a new owner on Discord now, so the copy has stopped.';
const _stays = 'What is here stays.';

final _notNew = find.text('Import a server when a Space is new.');

final _botGone = _copy(
  'running',
  const {},
  hostJson('copying', {'trouble': 'bot_gone', 'percent': 41}),
);
final _stopped = _copy('cancelled', {
  'finished_at': DateTime.now().millisecondsSinceEpoch,
}, hostJson('stopped', {'trouble': 'owner_changed', 'bot_left_at': 5}));

final _movePage = Routes.spaceSettingsPane(
  SpacePane.importExport,
  page: SpaceSubPage.import,
);

void main() {
  setUpAll(loadRealFonts);

  for (final viewport in ['phone-portrait', 'laptop-1280']) {
    for (final (name, route, overview, words) in [
      ('home-copying', Routes.channels, _copy('running'), _line),
      (
        'home-paused',
        Routes.channels,
        _copy('paused', {'problem': 'away', 'problem_code': 'discord_away'}),
        'The copy of Harbour has paused. Nothing is lost.',
      ),
      (
        'home-done',
        Routes.channels,
        _copy('done'),
        'Harbour is copied. Invite your people next.',
      ),
      (
        'page-copying',
        _movePage,
        _copy('running', const {}, hostJson('copying', {'percent': 41})),
        'Copying Harbour',
      ),
      (
        'home-bring',
        Routes.channels,
        _toBring('chosen'),
        viewport == 'phone-portrait'
            ? 'Bring Harbour, and more.'
            : 'Harbour is chosen. Start the copy next.',
      ),
      (
        'page-bring',
        _movePage,
        _toBring('none'),
        'You choose the server on the next page.',
      ),
      ('home-bot-gone', Routes.channels, _botGone, _needsYou),
      ('page-bot-gone', _movePage, _botGone, _gone),
      ('home-stopped', Routes.channels, _stopped, '$_changed $_stays'),
      ('page-stopped', _movePage, _stopped, _changed),
      ('page-done', _movePage, _copy('done'), 'Your server is here'),
    ]) {
      testWidgets('$name at $viewport', (tester) async {
        await renderSurface(
          tester,
          route,
          viewport,
          darkAndLight,
          '$name-$viewport-$darkAndLight',
          overrides: _owning(overview),
          afterSettle: (tester) async {
            expect(find.text(words), findsOneWidget);
            if (words case _line || _needsYou) _isThin(tester, words);
            if (name == 'page-stopped') expect(_notNew, findsNothing);
          },
        );
      });
    }
  }

  testWidgets('the line fits beside a channel in the narrow rail', (
    tester,
  ) async {
    await renderSurface(
      tester,
      '/channels/c-general',
      'desktop-narrow',
      'dark',
      'channel-copying-desktop-narrow-dark',
      overrides: [
        ..._owning(_copy('running')),
        channelRailExpandedProvider.overrideWith((ref) => false),
      ],
      afterSettle: (tester) async => expect(find.text(_line), findsOneWidget),
    );
  });
}

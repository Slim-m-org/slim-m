// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every slash-menu, apps-menu and palette entry says what picking it does,
/// from one mapping by kind: an icon, and words a screen reader hears.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_items.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_leading.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_query.dart';
import 'package:slimm_app/src/features/modules/entry_kind.dart';
import 'package:slimm_app/src/features/modules/providers/app_launch.dart';
import 'package:slimm_app/src/features/modules/widgets/app_launcher_sheet.dart';
import 'package:slimm_app/src/features/modules/widgets/entry_kind_style.dart';
import 'package:slimm_app/src/features/palette/widgets/command_palette_items.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

const _app = api.App(
  moduleId: 'low-poly-arena',
  command: 'open',
  name: 'Low Poly Arena',
  description: 'Shoot it out with the channel',
  module: api.ModuleInfo(name: 'Arena', verified: true),
);

const _command = api.SlashCommand(
  moduleId: 'dice',
  command: 'roll',
  name: 'roll',
  description: 'roll some dice',
);

const _bot = api.ChannelBotCommand(
  botUserId: 'bot-1',
  botUsername: 'pingbot',
  botDisplayName: 'Ping Bot',
  prefix: '!',
  name: 'ping',
  description: 'answer pong',
);

List<AutocompleteSuggestion> _slash() => autocompleteSuggestions(
  query: const AutocompleteQuery(
    kind: AutocompleteKind.command,
    term: '',
    start: 0,
    end: 1,
  ),
  custom: const [],
  members: const [],
  slashCommands: const [_command],
  apps: const [_app],
  botCommands: const [_bot],
);

AutocompleteSuggestion _row(String label) =>
    _slash().firstWhere((s) => s.label == label);

Widget _leading(AutocompleteSuggestion s) => MaterialApp(
  theme: buildTheme(Brightness.light, AppTokens.light),
  home: Scaffold(body: AutocompleteLeading(s)),
);

void main() {
  test('each slash-menu row is tagged with the kind of thing it does', () {
    expect(_row('/low-poly-arena').entryKind, EntryKind.app);
    expect(_row('/roll').entryKind, EntryKind.command);
    expect(_row('!ping').entryKind, EntryKind.command);
    expect(_row('/tableflip').entryKind, EntryKind.insertText);
  });

  test('an app row names its title and Open app, not its id twice', () {
    final detail = _row('/low-poly-arena').detail!;
    expect(detail, startsWith('Low Poly Arena · Open app'));
    expect(detail, contains('Shoot it out with the channel'));
  });

  test('an app whose summary repeats its title does not say it twice', () {
    const same = api.App(
      moduleId: 'chess',
      command: 'open',
      name: 'Chess',
      description: 'chess',
    );
    final rows = autocompleteSuggestions(
      query: const AutocompleteQuery(
        kind: AutocompleteKind.command,
        term: 'chess',
        start: 0,
        end: 6,
      ),
      custom: const [],
      members: const [],
      apps: const [same],
    );
    expect(rows.single.detail, 'Chess · Open app');
  });

  test('a bot command shows the bot avatar, not a generic icon', () {
    expect(_row('!ping').userId, 'bot-1');
  });

  test('the three kinds have different icons and words', () {
    final icons = {for (final k in EntryKind.values) k.icon};
    final words = {for (final k in EntryKind.values) k.label};
    expect(icons, hasLength(EntryKind.values.length));
    expect(words, hasLength(EntryKind.values.length));
  });

  testWidgets('the leading mark is the icon of its kind', (tester) async {
    for (final (label, kind) in [
      ('/low-poly-arena', EntryKind.app),
      ('/roll', EntryKind.command),
      ('/tableflip', EntryKind.insertText),
    ]) {
      await tester.pumpWidget(_leading(_row(label)));
      expect(find.byIcon(kind.icon), findsOneWidget, reason: label);
    }
  });

  test('a screen reader hears the kind once', () {
    expect(
      autocompleteSemanticLabel(_row('/tableflip')),
      '/tableflip, Insert text, flip a table',
    );
    expect(
      autocompleteSemanticLabel(_row('/roll')),
      startsWith('/roll, Run command, '),
    );
    final app = autocompleteSemanticLabel(_row('/low-poly-arena'));
    expect('Open app'.allMatches(app), hasLength(1));
  });

  test('the palette lists apps with the same icon and words', () {
    final items = buildActionItems(
      'arena',
      false,
      apps: const [_app],
      appChannelId: 'c1',
    );
    final item = items.single;
    expect(item.leading, EntryKind.app.icon);
    expect(item.hint, EntryKind.app.label);
    expect(item.semanticLabel, 'Low Poly Arena, Open app');
  });

  test('the palette offers no app where there is no channel to open it in', () {
    final items = buildActionItems('arena', false, apps: const [_app]);
    expect(items, isEmpty);
  });

  testWidgets('the apps menu draws the app icon and says Open app', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const long = api.App(
      moduleId: 'long',
      command: 'open',
      name: 'An App With A Remarkably Long Name That Must Truncate Cleanly',
      description:
          'A summary that runs on and on, well past what one row can hold',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLaunchProvider.overrideWith((ref) async => const [_app, long]),
        ],
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: TextButton(
                onPressed: () => showAppLauncherSheet(context, ref, 'c1'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await pumpFrames(tester);

    expect(find.byIcon(EntryKind.app.icon), findsNWidgets(2));
    expect(find.textContaining('Open app · Shoot it out'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

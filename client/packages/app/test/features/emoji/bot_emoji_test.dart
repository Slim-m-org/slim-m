// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An emoji a bot brought along is drawn wherever it was written, offered nowhere, and
/// listed at its bot alone.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/canvas/widgets/canvas_note_field.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_query.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_watch.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_emoji_browse.dart';
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/widgets/custom_emoji_image.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_picker_panel.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_picker_sheets.dart';
import 'package:slimm_app/src/features/settings/screens/admin/bots_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/emoji_screen.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/bot_menu.dart';
import '../../support/fake_api.dart';

const _spaces = {
  'id': 'e-space',
  'name': 'coin_space',
  'uploader_id': 'u',
  'created_at': 1,
};
const _bots = {
  'id': 'e-bot',
  'name': 'coin_made_up',
  'uploader_id': null,
  'created_at': 2,
  'bot': {'id': 'bot-ledger', 'name': 'Coin'},
};

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json'},
);

/// Answers the ids of the emoji the app removed.
Future<({List<String> removed, ProviderContainer container})> _pump(
  WidgetTester tester,
  Widget home, {
  Size size = const Size(390, 1200),
  int removes = 204,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final removed = <String>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      myPermissionsProvider.overrideWithValue(~0),
      sessionProvider.overrideWithValue(
        SessionStore(
          tokens: const TokenPair(
            userId: 'user-1',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        ),
      ),
      mockApiOverride(
        withSpaceSettings((request) {
          final path = request.url.path;
          if (request.method == 'DELETE') {
            if (removes != 204) return _json({'error': 'no'}, removes);
            removed.add(path);
            return http.Response('', 204);
          }
          return switch (path) {
            '/emoji' => _json([_spaces, if (removed.isEmpty) _bots]),
            '/bots' => _json([
              for (final id in ['bot-ledger', 'bot-plain'])
                {
                  'user_id': id,
                  'username': id,
                  'display_name': id == 'bot-ledger' ? 'Ledger' : 'Plain',
                  'created_at': 0,
                  'token_name': 'T',
                  'permissions': 0,
                },
            ]),
            _ => _json(<Object>[]),
          };
        }),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: home,
      ),
    ),
  );
  await pumpFrames(tester);
  return (removed: removed, container: container);
}

Finder _image(String id) =>
    find.byWidgetPredicate((w) => w is CustomEmojiImage && w.emojiId == id);

Widget _page(Widget child) =>
    Scaffold(body: SizedBox(height: 500, child: child));

void main() {
  final surfaces = <String, Widget>{
    'the reaction picker': _page(
      EmojiPickerPanel(onSelect: (_) {}, onClose: () {}),
    ),
    'the composer picker': _page(
      ComposerEmojiPicker(onSelect: (_) {}, onClose: () {}),
    ),
    'the phone sheet': _page(SpaceEmojiSheetBody(onSelect: (_) {})),
    'the phone panel': _page(
      SpaceEmojiSheetBody(onSelect: (_) {}, compact: true),
    ),
    'the emoji settings': const Scaffold(
      body: SingleChildScrollView(child: EmojiPane()),
    ),
  };
  for (final MapEntry(key: name, value: surface) in surfaces.entries) {
    testWidgets("$name shows the Space's emoji and not a bot's", (
      tester,
    ) async {
      await _pump(tester, surface);
      final search = find.bySemanticsLabel(RegExp('Search .*emoji'));
      if (search.evaluate().isNotEmpty) {
        await tester.enterText(search.first, 'coin');
        await pumpFrames(tester);
      }
      expect(_image('e-space'), findsWidgets);
      expect(_image('e-bot'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('completing a name offers the Space\'s alone', (tester) async {
    late List<Object> offers;
    final page = await _pump(
      tester,
      Consumer(
        builder: (context, ref, _) {
          offers = watchAutocompleteSuggestions(
            ref,
            query: autocompleteQueryAt(':coin_', 6),
            channelId: 'c',
            slashCommands: const [],
            apps: const [],
            botCommands: const [],
            gifSearch: false,
          );
          return const SizedBox();
        },
      ),
    );
    expect(offers, hasLength(1));
    expect(page.container.read(customEmojiIndexProvider), {
      'coin_space': 'e-space',
      'coin_made_up': 'e-bot',
    }, reason: 'a message still draws both');
  });

  testWidgets('a canvas note offers the Space\'s alone', (tester) async {
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await _pump(
      tester,
      Scaffold(
        body: CanvasNoteField(controller: controller, focusNode: focus),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    controller.value = const TextEditingValue(
      text: ':coin_',
      selection: TextSelection.collapsed(offset: 6),
    );
    await pumpFrames(tester);
    expect(_image('e-space'), findsOneWidget);
    expect(_image('e-bot'), findsNothing);
  });

  for (final size in const [Size(390, 1200), Size(1280, 900)]) {
    testWidgets("at ${size.width} a bot's own are listed and removed at it", (
      tester,
    ) async {
      final page = await _pump(tester, const BotsScreen(), size: size);
      await openBotMenu(tester);
      await tester.tap(botMenuItem('Emoji'));
      await pumpFrames(tester, frames: 30);
      expect(find.text("Ledger's emoji"), findsOneWidget);
      expect(find.text('Coin'), findsOneWidget);
      expect(_image('e-bot'), findsOneWidget);
      expect(_image('e-space'), findsNothing);
      expect(
        tester.getRect(_image('e-bot')).left,
        tester.getRect(find.text("Ledger's emoji")).left,
      );

      await tester.tap(find.bySemanticsLabel('Remove Coin'));
      await pumpFrames(tester, frames: 30);
      expect(page.removed, isEmpty);
      await tester.tap(find.widgetWithText(AppButton, 'Remove'));
      await pumpFrames(tester, frames: 30);
      expect(page.removed, ['/emoji/e-bot']);
      expect(_image('e-bot'), findsNothing);
      expect(find.text('None left.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a refused removal says so at the emoji', (tester) async {
    await _pump(tester, const BotsScreen(), removes: 403);
    await openBotMenu(tester);
    await tester.tap(botMenuItem('Emoji'));
    await pumpFrames(tester, frames: 30);
    await tester.tap(find.bySemanticsLabel('Remove Coin'));
    await pumpFrames(tester, frames: 30);
    await tester.tap(find.widgetWithText(AppButton, 'Remove'));
    await pumpFrames(tester, frames: 30);
    expect(
      find.text(
        'Could not remove the emoji Coin: you are not allowed to do that.',
      ),
      findsOneWidget,
    );
    expect(_image('e-bot'), findsOneWidget);
  });

  testWidgets('a bot without any has no such entry', (tester) async {
    await _pump(tester, const BotsScreen());
    await openBotMenu(tester, index: 1);
    expect(botMenuItem('Permissions'), findsOneWidget);
    expect(botMenuItem('Emoji'), findsNothing);
  });
}

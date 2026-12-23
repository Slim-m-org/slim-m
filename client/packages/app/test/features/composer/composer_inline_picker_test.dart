// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The phone's emoji and GIF picker as a panel in the keyboard space: the same
/// two tabs the pointer popover has, GIF search left alone until asked for,
/// and the grid scrolling under the home indicator.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/providers/composer_panel.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_inline_picker.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_picker_switch.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart' show SlimmDatabase;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

ProviderContainer _container([List<Override> extra = const []]) =>
    ProviderContainer(
      overrides: [
        ...extra,
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        databaseProvider.overrideWith((ref) async {
          final db = SlimmDatabase(NativeDatabase.memory());
          ref.onDispose(db.close);
          return db;
        }),
        mockApiOverride(
          (request) async => http.Response(
            jsonEncode({'results': <Object?>[]}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      ],
    );

Future<void> _open(
  WidgetTester tester, {
  ComposerPanelRequest request = const ComposerPanelRequest(
    ComposerPanel.emoji,
  ),
  bool showGifTab = true,
  List<Override> extra = const [],
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = const FakeViewPadding(bottom: 34);
  tester.view.viewPadding = const FakeViewPadding(bottom: 34);
  addTearDown(tester.view.reset);
  final container = _container(extra);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ComposerInlinePicker(
              request: request,
              height: 380,
              showGifTab: showGifTab,
              onSelectEmoji: (_) {},
              onPickedGif: (_) {},
              onClose: () {},
            ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

bool _searchFocused(WidgetTester tester) => tester
    .widgetList<EditableText>(find.byWidgetPredicate((w) => w is EditableText))
    .any((field) => field.focusNode.hasFocus);

void main() {
  testWidgets('a phone gets both tabs, not emoji alone', (tester) async {
    await _open(tester);

    expect(find.byKey(ComposerPickerSwitch.emojiKey), findsOneWidget);
    expect(find.byKey(ComposerPickerSwitch.gifKey), findsOneWidget);
  });

  testWidgets('a deployment with no gif provider gets no GIFs tab', (
    tester,
  ) async {
    await _open(tester, showGifTab: false);

    expect(find.byKey(ComposerPickerSwitch.gifKey), findsNothing);
  });

  testWidgets('the emoji grid scrolls under the home indicator', (
    tester,
  ) async {
    await _open(
      tester,
      extra: [
        customEmojiProvider.overrideWith(
          (ref) async => [
            for (var i = 0; i < 80; i++)
              api.CustomEmoji(
                id: 'e$i',
                name: 'e$i',
                uploaderId: 'u1',
                createdAt: 1,
              ),
          ],
        ),
      ],
    );

    final frame = tester.getRect(find.byKey(const Key('composer-panel-frame')));
    final grid = tester.getRect(find.byWidgetPredicate((w) => w is GridView));
    expect(frame.bottom, closeTo(844, 0.5));
    expect(
      grid.bottom,
      greaterThan(844 - 34),
      reason: 'the grid reaches into the strip under the home indicator',
    );
  });

  testWidgets('the panel is full width and a compact top row leads its grid', (
    tester,
  ) async {
    await _open(
      tester,
      extra: [
        customEmojiProvider.overrideWith(
          (ref) async => [
            for (var i = 0; i < 80; i++)
              api.CustomEmoji(
                id: 'e$i',
                name: 'e$i',
                uploaderId: 'u1',
                createdAt: 1,
              ),
          ],
        ),
      ],
    );

    final frame = tester.getRect(find.byKey(const Key('composer-panel-frame')));
    final field = tester.getRect(
      find.descendant(
        of: find.byKey(const Key('composer-panel-frame')),
        matching: find.byWidgetPredicate((w) => w is AppInput),
      ),
    );
    final switcher = tester.getRect(find.byKey(ComposerPickerSwitch.gifKey));
    final grid = tester.getRect(find.byWidgetPredicate((w) => w is GridView));
    expect(frame.left, 0);
    expect(frame.right, 390);
    expect(
      field.top - frame.top,
      lessThanOrEqualTo(AppSpacing.s12),
      reason: 'no grab handle or padding above the search',
    );
    expect(
      (field.center.dy - switcher.center.dy).abs(),
      lessThan(1),
      reason: 'search and the switch share one row',
    );
    expect(switcher.right, lessThanOrEqualTo(frame.right));
    expect(field.right, lessThanOrEqualTo(switcher.left));
    expect(
      grid.top - frame.top,
      lessThanOrEqualTo(AppSizes.rowTouch + AppSpacing.s8),
      reason: 'the first grid row starts right under the one top row',
    );
  });

  testWidgets('the GIF tab keeps search, favorites and the switch in one row', (
    tester,
  ) async {
    await _open(tester, request: const ComposerPanelRequest(ComposerPanel.gif));

    final input = tester.getRect(find.byWidgetPredicate((w) => w is AppInput));
    final gif = tester.getRect(find.byKey(ComposerPickerSwitch.gifKey));
    final emoji = tester.getRect(find.byKey(ComposerPickerSwitch.emojiKey));
    expect((input.center.dy - gif.center.dy).abs(), lessThan(1));
    expect((gif.center.dy - emoji.center.dy).abs(), lessThan(1));
    expect(input.right, lessThanOrEqualTo(emoji.left));
    expect(gif.right, lessThanOrEqualTo(390 - AppSpacing.s4 + 0.5));
    expect(input.left, greaterThanOrEqualTo(AppSpacing.s4 - 0.5));
  });

  testWidgets('browsing GIFs leaves the keyboard down', (tester) async {
    await _open(tester, request: const ComposerPanelRequest(ComposerPanel.gif));

    expect(_searchFocused(tester), isFalse);
  });

  testWidgets('a /gif query puts the cursor in the search', (tester) async {
    await _open(
      tester,
      request: const ComposerPanelRequest(ComposerPanel.gif, gifQuery: 'cats'),
    );

    expect(_searchFocused(tester), isTrue);
  });
}

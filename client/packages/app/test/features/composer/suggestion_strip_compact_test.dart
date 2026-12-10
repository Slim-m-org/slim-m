// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Under the compact width an `@` or `:` trigger offers its suggestions as
/// one row of chips above the field; a slash command and a wide window keep
/// the list.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_items.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_strip.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart'
    show membersProvider;
import 'package:slimm_data/data.dart' show SlimmDatabase;
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../ui_snapshot_support.dart';

const _keyboard = 336.0;
final _strip = find.bySubtype<ComposerAutocompleteStrip>();
final _list = find.bySubtype<ComposerAutocomplete>();
final _field = find.bySubtype<EditableText>();
final _chipNames = find.descendant(
  of: _strip,
  matching: find.bySubtype<Text>(),
);

Future<({ProviderContainer container, SlimmDatabase db})> _open(
  WidgetTester tester, {
  required Size size,
  required String text,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.viewInsets = const FakeViewPadding(bottom: _keyboard);
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        routerConfig: fixtureRouter('/channels/c-general'),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 350));
  await tester.showKeyboard(_field.last);
  await tester.enterText(_field.last, text);
  await waitUntil(
    tester,
    () =>
        !text.startsWith('@') ||
        fixture.container.read(membersProvider).hasValue,
    reason: 'the roster loads once @ asks for it',
  );
  await tester.pump();
  return fixture;
}

const _phone = Size(390, 844);

void main() {
  setUpAll(loadRealFonts);
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  testWidgets('@ on a phone is one row of chips sitting on the field', (
    tester,
  ) async {
    final fixture = await _open(tester, size: _phone, text: '@');

    expect(_strip, findsOneWidget);
    expect(_list, findsNothing);
    final strip = tester.getRect(_strip);
    final field = tester.getRect(_field.last);
    expect(strip.height, lessThanOrEqualTo(AppSizes.rowTouch + AppSpacing.s8));
    expect(strip.bottom, lessThanOrEqualTo(field.top));
    expect(field.top - strip.bottom, lessThan(AppSizes.rowTouch));
    expect(field.bottom, lessThanOrEqualTo(_phone.height - _keyboard));

    final names = tester.widgetList<Text>(_chipNames).toList();
    expect(names.length, greaterThan(1), reason: 'more than one is offered');
    final rects = [
      for (final e in _chipNames.evaluate())
        tester.getRect(find.byWidget(e.widget)),
    ];
    for (var i = 1; i < rects.length; i++) {
      expect(rects[i].center.dy, closeTo(rects.first.center.dy, 1));
      expect(rects[i].left, greaterThan(rects[i - 1].right));
    }
    expect(tester.takeException(), isNull);
    await teardownFixture(tester, fixture.container, fixture.db);
  }, variant: ios);

  testWidgets('tapping a chip inserts it and closes the strip', (tester) async {
    final fixture = await _open(tester, size: _phone, text: '@');

    final name = tester.widget<Text>(_chipNames.first).data!;
    await tester.tap(_chipNames.first);
    await tester.pump();

    final typed = tester.widget<EditableText>(_field.last).controller.text;
    expect(typed, startsWith('@'));
    expect(typed, endsWith(' '));
    expect(typed.length, greaterThan(2), reason: 'picked: $name');
    expect(_strip, findsNothing);
    await teardownFixture(tester, fixture.container, fixture.db);
  }, variant: ios);

  testWidgets('an emoji trigger on a phone is the strip too', (tester) async {
    final fixture = await _open(tester, size: _phone, text: ':smi');

    expect(_strip, findsOneWidget);
    expect(_list, findsNothing);
    await teardownFixture(tester, fixture.container, fixture.db);
  }, variant: ios);

  testWidgets('a chip tells apart two people who share a name, and an emoji '
      'reads as its short name', (tester) async {
    const suggestions = [
      AutocompleteSuggestion(insert: '@sam ', label: 'Sam', detail: '@sam'),
      AutocompleteSuggestion(insert: '@sam2 ', label: 'Sam', detail: '@sam2'),
      AutocompleteSuggestion(insert: '@ida ', label: 'Ida', detail: '@ida'),
      AutocompleteSuggestion(
        insert: 'x ',
        label: 'grinning face with big eyes',
        detail: ':smiley:',
        shortLabel: 'smiley',
        glyph: 'x',
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: ComposerAutocompleteStrip(
            suggestions: suggestions,
            selected: 0,
            onPick: (_) {},
            onHover: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('@sam'), findsOneWidget);
    expect(find.text('@sam2'), findsOneWidget);
    expect(find.text('@ida'), findsNothing);
    expect(find.text('smiley'), findsOneWidget);
    expect(find.text('grinning face with big eyes'), findsNothing);
    expect(find.text(':smiley:'), findsNothing);
  });

  testWidgets('a slash command on a phone keeps the list', (tester) async {
    final fixture = await _open(tester, size: _phone, text: '/');

    expect(_list, findsOneWidget);
    expect(_strip, findsNothing);
    await teardownFixture(tester, fixture.container, fixture.db);
  }, variant: ios);

  testWidgets('a wide window keeps the list for @', (tester) async {
    final fixture = await _open(tester, size: const Size(1280, 800), text: '@');

    expect(_list, findsOneWidget);
    expect(_strip, findsNothing);
    await teardownFixture(tester, fixture.container, fixture.db);
  });
}

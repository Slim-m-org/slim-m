// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one colour row and picker: recent colours shared between places, what
/// Done, Cancel and None keep, the sizes on a phone and a computer, the
/// keyboard and the spoken names.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/members/widgets/colour_choice_row.dart';
import 'package:slimm_app/src/features/members/widgets/role_color.dart';
import 'package:slimm_app/src/features/settings/screens/admin/role_colour_section.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/recent_colours.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../support/async_wait.dart';
import '../support/colour_picking.dart';

class _Page extends StatefulWidget {
  const _Page({super.key, required this.takesAnyColour, required this.locked});

  final bool takesAnyColour;
  final bool locked;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  RoleColour role = (index: 6, rgb: null);
  Color profile = const Color(0xFF102030);
  final told = <RoleColour>[];

  @override
  Widget build(BuildContext context) => ListView(
    children: [
      RoleColourSection(
        value: role,
        name: 'Nick',
        takesAnyColour: widget.takesAnyColour,
        onChanged: widget.locked
            ? null
            : (next) => setState(() {
                told.add(next);
                role = next;
              }),
      ),
      ColourChoiceRow(
        label: 'Profile colour',
        colour: profile,
        onPicked: (next) => setState(() => profile = next),
      ),
    ],
  );
}

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  Size size = const Size(1280, 800),
  double scale = 1,
  Map<String, Object> stored = const {},
  bool takesAnyColour = true,
  bool locked = false,
}) async {
  SharedPreferences.setMockInitialValues(stored);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final container = ProviderContainer(
    overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
  );
  addTearDown(container.dispose);
  await container.read(recentColoursProvider.notifier).restore();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: _Page(
            key: _pageKey,
            takesAnyColour: takesAnyColour,
            locked: locked,
          ),
        ),
      ),
    ),
  );
  await pumpFrames(tester);
  return container;
}

List<String> _recents(ProviderContainer c) => c.read(recentColoursProvider);

final _pageKey = GlobalKey<_PageState>();

_PageState _page(WidgetTester tester) => _pageKey.currentState!;

Finder _swatch(String hex) => find.bySemanticsLabel('Recent colour $hex');

const _three = {
  recentColoursKey: ['#111111', '#222222', '#333333', '#444444'],
};

void main() {
  testWidgets('a colour kept in one place is offered in the other', (
    tester,
  ) async {
    final container = await _pump(tester);
    await pickHex(tester, 'Profile colour', '#AABBCC');
    expect(_recents(container), ['#aabbcc']);

    await openColourRow(tester, 'Role colour');
    await tapAndPump(tester, _swatch('#AABBCC'));
    await tapAndPump(tester, doneButton);
    expect(_page(tester).role, (index: null, rgb: 0xAABBCC));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(recentColoursKey), ['#aabbcc']);
  });

  testWidgets('newest first, no doubles, and the picker shows three', (
    tester,
  ) async {
    final container = await _pump(tester);
    for (final hex in ['#111111', '#222222', '#333333', '#444444', '#222222']) {
      await pickHex(tester, 'Profile colour', hex);
    }
    expect(_recents(container), ['#222222', '#444444', '#333333', '#111111']);

    await openColourRow(tester, 'Role colour');
    for (final hex in ['#222222', '#444444', '#333333']) {
      expect(_swatch(hex), findsOne);
    }
    expect(_swatch('#111111'), findsNothing);
    expect(
      tester.getCenter(_swatch('#222222')).dx,
      lessThan(tester.getCenter(_swatch('#444444')).dx),
    );
  });

  testWidgets('Cancel, Escape and None keep no colour', (tester) async {
    final container = await _pump(tester);
    await openColourRow(tester, 'Role colour');
    await tester.enterText(hexField, '#AABBCC');
    await tapAndPump(tester, find.text('Cancel'));

    await openColourRow(tester, 'Role colour');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpFrames(tester, frames: 20);
    expect(hexField, findsNothing);
    expect(_page(tester).told, isEmpty);

    await openColourRow(tester, 'Role colour');
    await tapAndPump(tester, find.bySemanticsLabel('No colour'));
    expect(_page(tester).told, [noRoleColour]);
    expect(colourRow('Role colour'), findsOne);
    expect(find.text('None'), findsOne);
    expect(_recents(container), isEmpty);
  });

  testWidgets('Done on the colour already in use changes nothing', (
    tester,
  ) async {
    await _pump(tester);
    await openColourRow(tester, 'Role colour');
    await tapAndPump(tester, doneButton);
    expect(_page(tester).told, isEmpty);
    expect(_page(tester).role, (index: 6, rgb: null));
  });

  testWidgets('a place with no none offers none', (tester) async {
    await _pump(tester);
    await openColourRow(tester, 'Profile colour');
    expect(find.bySemanticsLabel('No colour'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('^Recent colour')), findsNothing);
  });

  testWidgets('an older server gets the ten colours in the picker place', (
    tester,
  ) async {
    await _pump(tester, takesAnyColour: false);
    await openColourRow(tester, 'Role colour');
    expect(hexField, findsNothing);
    expect(find.bySemanticsLabel('Role colour: Neutral'), findsNothing);
    await tapAndPump(tester, find.bySemanticsLabel('Role colour: Teal'));
    expect(_page(tester).role, (index: 9, rgb: null));
  });

  testWidgets('without the right the row is dimmed and does nothing', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, locked: true);
    await openColourRow(tester, 'Role colour');
    expect(hexField, findsNothing);
    expect(find.text('None'), findsNothing);
    final data = tester.getSemantics(colourRow('Role colour'));
    expect(data.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
    semantics.dispose();
  });

  for (final (size, scale) in [
    (const Size(1280, 800), 1.0),
    (const Size(390, 844), 1.0),
    (const Size(390, 844), 1.3),
    (const Size(320, 844), 1.0),
    (const Size(320, 844), 1.3),
  ]) {
    testWidgets('the row and picker fit $size at text $scale', (tester) async {
      await _pump(tester, size: size, scale: scale, stored: _three);
      final phone = size.width < kCompactWidth;
      final row = tester.getRect(colourRow('Role colour'));
      expect(row.height, inInclusiveRange(56, scale > 1 ? 80 : 56));

      await openColourRow(tester, 'Role colour');
      expect(tester.takeException(), isNull);
      final square = tester.getRect(
        find.bySemanticsLabel('Saturation and brightness'),
      );
      expect(square.height, inInclusiveRange(120, 140));
      if (!phone) expect(square.width, inInclusiveRange(240, 280));

      final all = square.expandToInclude(tester.getRect(doneButton));
      expect(all.left, greaterThanOrEqualTo(0));
      expect(all.right, lessThanOrEqualTo(size.width));
      expect(all.bottom, lessThanOrEqualTo(size.height));
      final scroll = Scrollable.maybeOf(tester.element(doneButton));
      expect(scroll?.position.maxScrollExtent ?? 0, 0, reason: 'no scrolling');
      if (!phone) return;
      for (final target in [
        _swatch('#111111'),
        find.bySemanticsLabel('No colour'),
        find.bySemanticsLabel('Neutral colour'),
        doneButton,
        hexField,
      ]) {
        expect(tester.getSize(target).height, greaterThanOrEqualTo(44));
      }
      expect(
        tester.getSize(find.bySemanticsLabel('Hue')).height,
        greaterThanOrEqualTo(44),
      );
    });
  }

  testWidgets('the picker still works above a keyboard at 320', (tester) async {
    await _pump(tester, size: const Size(320, 640), stored: _three);
    await openColourRow(tester, 'Role colour');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await pumpFrames(tester);
    expect(tester.takeException(), isNull);
    await tester.enterText(hexField, '#AABBCC');
    await tapAndPump(tester, doneButton);
    expect(_page(tester).role, (index: null, rgb: 0xAABBCC));
  });

  testWidgets('Enter keeps straight after opening', (tester) async {
    final container = await _pump(tester);
    await openColourRow(tester, 'Profile colour');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester, frames: 20);
    expect(hexField, findsNothing);
    expect(_recents(container), ['#102030']);
  });

  testWidgets('the popover leaves the row it was opened from in sight', (
    tester,
  ) async {
    await _pump(tester);
    final value = tester.getRect(find.text('#102030'));
    await openColourRow(tester, 'Profile colour');
    final square = tester.getRect(
      find.bySemanticsLabel('Saturation and brightness'),
    );
    expect(square.right, lessThan(value.left));
  });

  testWidgets('Enter keeps from the square, and the arrows move it', (
    tester,
  ) async {
    await _pump(tester);
    await openColourRow(tester, 'Role colour');
    String typed() => tester.widget<AppInput>(hexField).controller!.text;
    final before = typed();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(typed(), isNot(before), reason: 'Tab reaches the square');
    final squared = typed();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(typed(), isNot(squared), reason: 'and Tab reaches the hue');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester, frames: 20);
    expect(hexField, findsNothing);
    expect(_page(tester).role.rgb, isNotNull);
  });

  testWidgets('the row and the picker say their names', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, stored: _three);
    final red = hexOfColour(rolePalette[6].color);
    expect(find.bySemanticsLabel('Role colour, $red'), findsOne);
    await openColourRow(tester, 'Role colour');
    for (final name in [
      'Saturation and brightness',
      'Hue',
      'Hex colour',
      'Recent colour #111111',
      'No colour',
      'Neutral colour',
      'Cancel',
      'Done',
    ]) {
      expect(find.bySemanticsLabel(name), findsOne, reason: name);
    }
    semantics.dispose();
  });

  test('the canvas list of before is read once', () async {
    SharedPreferences.setMockInitialValues({
      legacyCanvasColoursKey: ['#abcdef', 'nope', '#123456'],
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(recentColoursProvider.notifier).restore();
    expect(_recents(container), ['#abcdef', '#123456']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(recentColoursKey), ['#abcdef', '#123456']);

    await prefs.setStringList(legacyCanvasColoursKey, ['#000000']);
    await container.read(recentColoursProvider.notifier).restore();
    expect(_recents(container), ['#abcdef', '#123456']);
  });
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile card as it opens from a roster row, for people with nothing to
/// show and people with everything, as a popover and as a phone sheet. PNGs
/// and their measured heights are written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/members/providers/profile_card_layout.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/settings/providers/resolved_theme.dart';
import 'package:slimm_design_system/design_system.dart';

import '../support/mid_flight_capture.dart';
import '../support/profile_card_people.dart';
import '../ui_snapshot_support.dart';
import 'ui_snapshot_themes_fixture.dart';

final _layouts = {
  for (final (name, layout) in const [
    ('a', ProfileCardLayout.tiles),
    ('b', ProfileCardLayout.menu),
  ])
    name: [profileCardLayoutProvider.overrideWithValue(layout)],
};

typedef _Device = ({Size size, AppPointerKind pointer});

/// Tall enough that a sheet shows all of itself.
const _devices = <String, _Device>{
  'desktop': (size: Size(700, 1700), pointer: AppPointerKind.mouse),
  'phone': (size: Size(390, 2200), pointer: AppPointerKind.touch),
};

Rect _cardRect(WidgetTester tester) {
  final slot = tester.element(
    find.byKey(const Key('member-profile-avatar-slot')),
  );
  late RenderBox box;
  slot.visitAncestorElements((element) {
    if (element.widget is! MemberProfileBody) return true;
    box = element.renderObject! as RenderBox;
    return false;
  });
  return box.localToGlobal(Offset.zero) & box.size;
}

/// One line per picture, for whoever crops them.
void _note(String name, Rect card) {
  if (!writingSnapshots) return;
  Directory(snapshotDir).createSync(recursive: true);
  File('$snapshotDir/$name.json').writeAsStringSync(
    jsonEncode({
      'left': card.left,
      'top': card.top,
      'width': card.width,
      'height': card.height,
    }),
  );
}

Future<void> _capture(
  WidgetTester tester, {
  required String name,
  required CardPerson person,
  required _Device device,
  required List<Override> layout,
  String theme = 'dark',
  double textScale = 1,
  Future<void> Function(WidgetTester tester)? open,
}) async {
  tester.view.physicalSize = device.size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final art = await cardArt(tester);
  final worn = snapshotThemes.containsKey(theme) ? null : officialSlot(theme);
  final container = ProviderContainer(
    overrides: [
      if (worn != null) ...themesFixture(selection: wearing(worn)),
      ...person.overrides(art),
      ...layout,
    ],
  );
  addTearDown(container.dispose);
  person.seed(container);
  const anchor = Key('anchor');
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: AppPointerInput(
        initial: device.pointer,
        child: RepaintBoundary(
          key: snapshotBoundary,
          child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            theme: worn == null
                ? snapshotThemeData(theme)
                : buildTheme(
                    worn.brightness,
                    container
                        .read(wornThemeProvider)
                        .showing(worn.brightness)
                        .tokens,
                  ),
            builder: appChromeBuilder,
            routerConfig: GoRouter(
              routes: [
                GoRoute(
                  path: '/',
                  builder: (_, _) => const Scaffold(
                    body: Align(
                      alignment: Alignment.topLeft,
                      child: SizedBox(key: anchor, width: 40, height: 40),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  Future<void> settle() async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  }

  await settle();
  unawaited(
    showMemberProfile(
      tester.element(find.byKey(anchor)),
      profile: person.profile,
      channelId: 'c-general',
    ),
  );
  await settle();
  if (open != null) {
    await open(tester);
    await settle();
  }
  if (worn != null) await decodePictures(tester);
  await expectSettled(tester, name);
  _note(name, _cardRect(tester));
  await writeSnapshot(tester, name);
  expect(tester.takeException(), isNull);
}

void main() {
  setUpAll(loadRealFonts);

  for (final MapEntry(key: layout, value: overrides) in _layouts.entries) {
    for (final MapEntry(key: deviceName, value: device) in _devices.entries) {
      for (final MapEntry(key: who, value: person) in cardPeople.entries) {
        final name = '$layout-$who-$deviceName';
        testWidgets('card $name', (tester) async {
          await _capture(
            tester,
            name: name,
            person: person,
            device: device,
            layout: overrides,
          );
        });
      }
      for (final (label, theme, scale) in const [
        ('light', 'light', 1.0),
        ('picture', 'heather', 1.0),
        ('130', 'dark', 1.3),
        ('200', 'dark', 2.0),
      ]) {
        final name = '$layout-other-$deviceName-$label';
        testWidgets('card $name', (tester) async {
          await _capture(
            tester,
            name: name,
            person: cardPeople['other']!,
            device: device,
            layout: overrides,
            theme: theme,
            textScale: scale,
          );
        });
      }
    }
  }

  for (final (who, button) in const [
    ('other', 'More for Juniper Vale'),
    ('own', 'Edit profile'),
  ]) {
    for (final MapEntry(key: deviceName, value: device) in _devices.entries) {
      final name = 'b-$who-$deviceName-open';
      testWidgets('card $name', (tester) async {
        await _capture(
          tester,
          name: name,
          person: cardPeople[who]!,
          device: device,
          layout: _layouts['b']!,
          open: (tester) => tester.tap(find.bySemanticsLabel(button)),
        );
      });
    }
  }
}

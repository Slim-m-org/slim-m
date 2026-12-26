// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Themes page: a tap wears a theme, own themes are made, opened, shared
/// and deleted from here, and every state says what it is.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/permissions.dart' show Perm;
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/theme_file_io.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'themes_fake_space.dart';
import 'themes_rig.dart';

final _pine = themeDoc('Pine', picture: treatment);

ThemesRig _rig({
  List<Map<String, dynamic>>? themes,
  int permissions = 0,
  bool owner = false,
  String? defaultId,
  ShippedThemes? assets,
}) => ThemesRig(
  assets: assets,
  space: FakeThemeSpace(
    permissions: permissions,
    owner: owner,
    defaultId: defaultId,
    themes:
        themes ??
        [shared('t1', _pine), shared('t2', themeDoc('Fern'), author: 'self')],
  ),
);

bool _marked(WidgetTester tester, String id) => tester
    .widgetList<Semantics>(
      find.descendant(
        of: themeTile(id),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.selected != null,
        ),
      ),
    )
    .first
    .properties
    .selected!;

Future<void> _openMenu(WidgetTester tester, String id) async {
  if (themeTile(id).evaluate().isEmpty) await reveal(tester, themeTile(id));
  await tester.ensureVisible(themeTile(id));
  await settle(tester);
  final gesture = await tester.startGesture(
    tester.getCenter(themeTile(id)),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryButton,
  );
  await gesture.up();
  await settle(tester);
}

List<String> _menu(WidgetTester tester) => [
  for (final item in tester.widgetList<AppMenuItem>(
    find.byWidgetPredicate((w) => w is AppMenuItem && w.label.isNotEmpty),
  ))
    item.label,
];

Future<void> _pick(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await settle(tester);
}

void main() {
  testWidgets('a tap on a slim-m, a plain, an own and a Space theme wears it '
      'and marks it alone', (tester) async {
    final rig = _rig();
    final own = await rig.container
        .read(myThemesProvider.notifier)
        .save(themeDoc('Moss'));
    await rig.wear(const ThemeSlot.plainDark());
    await rig.open(tester, page: 'themes');
    for (final id in [
      'official:dusk',
      'builtin:forest',
      'mine:$own',
      'space:t1',
    ]) {
      await tapIn(tester, themeTile(id));
      expect(rig.worn.showing(Brightness.light).source.key, id);
      expect(_marked(tester, id), isTrue, reason: id);
    }
    expect(rig.pictures.pictures.keys, ['space-t1']);
  });

  testWidgets('under System a theme that waits for the device says so', (
    tester,
  ) async {
    final rig = _rig();
    await rig.container
        .read(themeSelectionProvider.notifier)
        .setMode(ThemeMode.system);
    await rig.open(tester, page: 'themes');
    await tapIn(tester, themeTile('builtin:forest'));
    expect(rig.toasts, ['Forest is used when this device is dark.']);
    expect(rig.selection.dark.name, 'Forest');
    expect(rig.worn.showing(Brightness.light).name, 'Light');
  });

  testWidgets('nothing the app ships is read before the page or the row is '
      'open, and then only small pictures', (tester) async {
    final rig = _rig();
    await tester.pumpWidget(const SizedBox());
    expect(rig.shipped.read, isEmpty);
    await rig.open(tester, page: 'themes');
    await decode(tester);
    expect(rig.shipped.read, contains('dusk/preview.webp'));
    expect(rig.shipped.read, isNot(contains('dusk/picture.webp')));
    await tapIn(tester, themeTile('official:dusk'));
  });

  group('the menu', () {
    testWidgets('has one order: a slim-m theme', (tester) async {
      await _rig().open(tester, page: 'themes');
      await _openMenu(tester, 'official:dusk');
      expect(_menu(tester), [
        'Edit a copy',
        'Save as file',
        'About this picture',
      ]);
      await _pick(tester, 'About this picture');
      expect(find.textContaining('Trees by A Photographer'), findsOneWidget);
      expect(find.text('Open its page'), findsOneWidget);
    });

    testWidgets('a member removes only their own from the Space', (
      tester,
    ) async {
      await _rig().open(tester, page: 'themes');
      await _openMenu(tester, 'space:t1');
      expect(_menu(tester), ['Edit a copy', 'Save as file']);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      await _openMenu(tester, 'space:t2');
      expect(_menu(tester), ['Edit a copy', 'Save as file', 'Remove']);
    });

    for (final (who, permissions, owner) in [
      ('an admin', Perm.manageServer, false),
      ('the owner', 0, true),
    ]) {
      testWidgets('$who sets the default and removes any theme', (
        tester,
      ) async {
        final rig = _rig(permissions: permissions, owner: owner);
        await rig.open(tester, page: 'themes');
        await _openMenu(tester, 'space:t1');
        expect(_menu(tester), [
          'Edit a copy',
          'Set as Space default',
          'Save as file',
          'Remove',
        ]);
        await _pick(tester, 'Set as Space default');
        expect(rig.space.defaultId, 't1');
        expect(find.text('Space default, by Ren'), findsOneWidget);

        await _openMenu(tester, 'space:t1');
        await _pick(tester, 'Remove');
        expect(find.text('People using it keep their copy.'), findsOneWidget);
        expect(rig.space.themes, hasLength(2), reason: 'it asks first');
        await _pick(tester, 'Remove');
        expect(rig.space.themes.map((t) => t['id']), ['t2']);
      });
    }

    testWidgets('opens on Shift+F10 and closes on Escape with focus back', (
      tester,
    ) async {
      final rig = _rig();
      await rig.wear(const ThemeSlot.plainDark());
      await rig.open(tester, page: 'themes');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      for (var i = 0; i < 40; i++) {
        final at = FocusManager.instance.primaryFocus?.context;
        final inTile =
            at != null &&
            themeTile('official:dusk').evaluate().any((tile) {
              var found = false;
              at.visitAncestorElements((a) => !(found = a == tile));
              return found;
            });
        if (inTile) break;
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      final node = FocusManager.instance.primaryFocus;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settle(tester);
      expect(_menu(tester), contains('Edit a copy'));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(_menu(tester), isEmpty);
      expect(FocusManager.instance.primaryFocus, node);
    });

    testWidgets('on a phone a long press opens a titled sheet', (tester) async {
      final rig = _rig();
      await rig.open(tester, page: 'themes', size: phone);
      await reveal(tester, themeTile('space:t1'));
      await tester.longPress(themeTile('space:t1'));
      await settle(tester);
      expect(_menu(tester), contains('Edit a copy'));
      expect(find.text('From this Space, by Ren'), findsOneWidget);
    });
  });

  group('yours', () {
    testWidgets('empty says what to do, and New opens the editor', (
      tester,
    ) async {
      await _rig().open(tester, page: 'themes');
      await reveal(tester, byKey('theme-yours-empty'));
      expect(find.text('No themes yet.'), findsOneWidget);
      await tapIn(tester, byKey('theme-new'));
      expect(find.text('New theme'), findsOneWidget);
    });

    testWidgets('a file opens with its picture and lands here', (tester) async {
      final rig = _rig()
        ..pick = themeFile(
          themeDoc('Moss', picture: treatment.copyWith(data: forestPicture)),
        );
      await rig.open(tester, page: 'themes');
      await reveal(tester, byKey('theme-open-file'));
      await tester.runAsync(() async {
        await tester.tap(byKey('theme-open-file'));
        await Future<void>.delayed(const Duration(milliseconds: 400));
      });
      await settle(tester);
      final own = rig.container.read(myThemesProvider).single;
      expect(own.document.name, 'Moss');
      expect(rig.pictures.pictures[own.picture], isNotNull);
      expect(themeTile('mine:${own.id}'), findsOneWidget);
    });

    testWidgets('a bad file lists its problems at the top and adds nothing', (
      tester,
    ) async {
      final rig = _rig()
        ..pick = ThemeFilePick(
          fileName: 'bad.json',
          bytes: utf8.encode('{"format":"nope"}'),
        );
      await rig.open(tester, page: 'themes');
      await tapIn(tester, byKey('theme-open-file'));
      expect(find.text('Could not open bad.json.'), findsOneWidget);
      expect(rig.container.read(myThemesProvider), isEmpty);
    });

    testWidgets('while an action runs the rest waits', (tester) async {
      final rig = _rig()..pickGate = Completer();
      await rig.open(tester, page: 'themes');
      await tapIn(tester, byKey('theme-open-file'));
      expect(tester.widget<AppButton>(byKey('theme-new')).disabled, isTrue);
      await tapIn(tester, themeTile('builtin:forest'));
      expect(rig.worn.showing(Brightness.dark).name, isNot('Forest'));
      rig.pickGate!.complete(null);
      await settle(tester);
      expect(tester.widget<AppButton>(byKey('theme-new')).disabled, isFalse);
    });

    testWidgets('sharing names the member and says it worked', (tester) async {
      final rig = _rig();
      final id = await rig.container
          .read(myThemesProvider.notifier)
          .save(themeDoc('Moss'));
      await rig.open(tester, page: 'themes');
      await _openMenu(tester, 'mine:$id');
      await _pick(tester, 'Share with this Space');
      expect(rig.space.posted!['author'], 'Self');
      expect(rig.toasts, ['Shared with this Space.']);
    });

    testWidgets('a share the server refuses says why', (tester) async {
      final rig = _rig()
        ..space.refusesShare = jsonHttpResponse({
          'error': 'you have published 5 themes already',
        }, 409);
      final id = await rig.container
          .read(myThemesProvider.notifier)
          .save(themeDoc('Moss'));
      await rig.open(tester, page: 'themes');
      await _openMenu(tester, 'mine:$id');
      await _pick(tester, 'Share with this Space');
      expect(find.textContaining('published 5 themes'), findsOneWidget);
    });

    testWidgets('delete asks, and the theme in use stays in use', (
      tester,
    ) async {
      final rig = _rig();
      final id = await rig.container
          .read(myThemesProvider.notifier)
          .save(themeDoc('Moss'));
      await rig.open(tester, page: 'themes');
      await tapIn(tester, themeTile('mine:$id'));
      await _openMenu(tester, 'mine:$id');
      await _pick(tester, 'Delete');
      expect(find.text('Delete Moss?'), findsOneWidget);
      await _pick(tester, 'Delete');
      expect(rig.container.read(myThemesProvider), isEmpty);
      expect(rig.worn.showing(Brightness.dark).name, 'Moss');

      await tapIn(tester, byKey('theme-keep-mine:$id'));
      expect(rig.container.read(myThemesProvider).single.document.name, 'Moss');
    });

    testWidgets('Save as file writes the theme with its picture', (
      tester,
    ) async {
      final rig = _rig();
      await rig.open(tester, page: 'themes');
      await _openMenu(tester, 'official:dusk');
      await tester.tap(find.text('Save as file'));
      await decode(tester);
      await settle(tester);
      final (name, bytes) = rig.saved.single;
      expect(name, 'dusk.slimm-theme.json');
      final file = parseThemeFile(utf8.decode(bytes)).document!;
      expect(file.picture!.data, forestPicture);
    });
  });

  group('from this Space', () {
    testWidgets('a list that will not load says so once, with Retry', (
      tester,
    ) async {
      final rig = _rig()..space.listFails = true;
      await rig.open(tester, page: 'themes');
      await reveal(tester, byKey('themes-space-error'));
      expect(find.text("Could not load this Space's themes."), findsOneWidget);
      rig.space.listFails = false;
      await tapIn(tester, find.text('Retry'));
      await settle(tester);
      expect(themeTile('space:t1'), findsOneWidget);
    });

    testWidgets('an empty list says how to share one', (tester) async {
      await _rig(themes: []).open(tester, page: 'themes');
      await reveal(tester, byKey('theme-space-empty'));
      expect(find.text('Share one of yours from its menu.'), findsOneWidget);
    });

    testWidgets('tiles that load show nothing at first, then stand still', (
      tester,
    ) async {
      final rig = _rig()..space.listGate = Completer();
      await rig.open(tester, page: 'themes');
      final loading = find.bySemanticsLabel('Loading themes');
      await reveal(tester, loading);
      expect(loading, findsOneWidget);
      rig.space.listGate!.complete();
      await settle(tester);
      expect(loading, findsNothing);
      expect(themeTile('space:t1'), findsOneWidget);
    });

    testWidgets('a broken theme says why and does nothing', (tester) async {
      final rig = _rig(
        themes: [
          sharedFile('t1', 'Faint', failingDocument().toJson()),
          sharedFile('t2', 'Later', {'format': 'newer'}),
        ],
      );
      await rig.open(tester, page: 'themes');
      final before = rig.selection;
      await tapIn(tester, themeTile('space:t1'));
      await tapIn(tester, themeTile('space:t2'));
      expect(rig.selection, same(before));
      expect(find.text('Fails a contrast check.'), findsOneWidget);
    });

    testWidgets('Follow Space default is there only with a default, and off '
        'keeps what is on screen', (tester) async {
      final rig = _rig(defaultId: 't1');
      await rig.container
          .read(themeSelectionProvider.notifier)
          .setMode(ThemeMode.dark);
      await rig.container
          .read(spaceDefaultSlotProvider.notifier)
          .set(
            ThemeSlot(source: const SpaceThemeSource('t1'), document: _pine),
          );
      await rig.open(tester, page: 'themes');
      final toggle = find.descendant(
        of: byKey('theme-follow'),
        matching: find.byWidgetPredicate(
          (w) => w is AppToggle && w.onChanged != null,
        ),
      );
      await reveal(tester, toggle);
      await tapIn(tester, toggle);
      expect(rig.worn.followed!.name, 'Pine');
      await tapIn(tester, toggle);
      expect(rig.worn.followed, isNull);
      expect(rig.worn.showing(Brightness.dark).name, 'Pine');
    });

    testWidgets('no default, no switch', (tester) async {
      await _rig().open(tester, page: 'themes');
      await reveal(tester, themeTile('space:t2'));
      expect(byKey('theme-follow'), findsNothing);
    });
  });

  testWidgets('a picture that is missing says so and the theme still works', (
    tester,
  ) async {
    final rig = _rig(assets: ShippedThemes(withoutPictures: true));
    await rig.open(tester, page: 'themes');
    await decode(tester);
    expect(find.text('Picture missing'), findsOneWidget);
    await tapIn(tester, themeTile('official:dusk'));
    expect(rig.worn.showing(Brightness.dark).name, 'Dusk');
    expect(byKey('app_background_layer'), findsNothing);
  });

  testWidgets('a picture the Space will not send leaves the theme off and '
      'says so', (tester) async {
    final rig = _rig()..space.pictureFails = true;
    await rig.open(tester, page: 'themes');
    await tapIn(tester, themeTile('space:t1'));
    expect(byKey('themes-page-error'), findsOneWidget);
    expect(rig.worn.showing(Brightness.light).name, isNot('Pine'));
  });
}

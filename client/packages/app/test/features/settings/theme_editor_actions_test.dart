// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the theme editor does with a theme: save, save and apply, publish,
/// export, delete, and asking before unsaved changes are left.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_picture_card.dart';
import 'package:slimm_app/src/features/settings/providers/theme_draft.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_design_system/design_system.dart';

import 'themes_fake_space.dart';
import 'themes_rig.dart';

/// Preferences whose writes wait for [gate], as a disk does.
class _SlowStore extends InMemorySharedPreferencesStore {
  _SlowStore() : super.empty();

  final gate = Completer<void>();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    await gate.future;
    return super.setValue(valueType, key, value);
  }
}

/// Preferences that refuse every write, as a full or locked disk does.
class _FailingStore extends InMemorySharedPreferencesStore {
  _FailingStore() : super.empty();

  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      Future.error(StateError('disk full'));
}

Future<void> _rename(WidgetTester tester, String name) async {
  await tester.enterText(byKey('theme-editor-name'), name);
  await settle(tester);
}

/// The editor is gone and Themes is on top again.
void _expectThemes() {
  expect(byKey('theme-editor-preview'), findsNothing);
  expect(find.byTooltip('Back to Appearance'), findsOneWidget);
}

void _expectAsked(String way) {
  expect(byKey('theme-editor-confirm'), findsOneWidget, reason: way);
  expect(find.text('Discard your changes?'), findsOneWidget, reason: way);
}

Future<void> _keepEditing(WidgetTester tester, String way) async {
  await tapIn(tester, find.text('Keep editing'));
  expect(byKey('theme-editor-confirm'), findsNothing, reason: way);
  expect(byKey('theme-editor-preview'), findsOneWidget, reason: way);
}

void main() {
  testWidgets('Save keeps a new theme, wears it and goes back', (tester) async {
    final rig = ThemesRig();
    await rig.open(tester, page: 'editor');
    await _rename(tester, 'Dusk');
    await tapIn(tester, byKey('theme-editor-save'));

    final own = rig.container.read(myThemesProvider).single;
    expect(own.document.name, 'Dusk');
    expect(parseThemeJson(own.document.toJson()).problems, isEmpty);
    expect(rig.worn.showing(Brightness.dark).source, MineThemeSource(own.id));
    _expectThemes();
  });

  testWidgets('Save is off while it writes, so a second tap adds no second '
      'theme', (tester) async {
    final rig = ThemesRig();
    await rig.open(tester, page: 'editor');
    await _rename(tester, 'Once');
    final store = _SlowStore();
    SharedPreferencesStorePlatform.instance = store;

    await tester.tap(byKey('theme-editor-save'));
    await tester.pump();
    await tester.tap(byKey('theme-editor-save'), warnIfMissed: false);
    await tester.pump();
    expect(
      tester.widget<AppButton>(byKey('theme-editor-discard')).disabled,
      isTrue,
    );
    store.gate.complete();
    await settle(tester);

    final mine = rig.container.read(myThemesProvider);
    expect(mine.map((t) => t.document.name), ['Once']);
  });

  testWidgets('a save the device cannot write says so and stays open', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.open(tester, page: 'editor');
    await _rename(tester, 'Stuck');
    SharedPreferencesStorePlatform.instance = _FailingStore();
    await tapIn(tester, byKey('theme-editor-save'));
    expect(byKey('theme-editor-error'), findsOneWidget);
    expect(byKey('theme-editor-preview'), findsOneWidget);
  });

  testWidgets('a full device is said inline, not saved', (tester) async {
    final rig = ThemesRig();
    await rig.open(tester, page: 'editor');
    final preview = tester.getRect(byKey('theme-editor-preview'));
    final mine = rig.container.read(myThemesProvider.notifier);
    final filler = ThemeEditorSeed.fromBase('dark').document;
    for (var i = 0; i < myThemesMax; i++) {
      await mine.save(filler);
    }

    await tapIn(tester, byKey('theme-editor-save'));
    expect(
      tester.getRect(byKey('theme-editor-error')).top,
      greaterThan(preview.bottom),
    );
    expect(tester.getRect(byKey('theme-editor-preview')), preview);
    expect(
      find.text('This device holds 50 themes. Delete one first.'),
      findsOneWidget,
    );
  });

  testWidgets('saving the own theme in use changes what is on screen', (
    tester,
  ) async {
    final rig = ThemesRig();
    final id = await rig.container
        .read(myThemesProvider.notifier)
        .save(themeDoc('In use'));
    final own = rig.container.read(myThemesProvider).single;
    await rig.wear(slotOfMine(own));
    await rig.open(
      tester,
      page: 'editor',
      seed: ThemeEditorSeed(own.document, mineId: id),
    );
    expect(find.text('Edit theme'), findsOneWidget);
    await _rename(tester, 'In use, renamed');
    await tapIn(tester, byKey('theme-editor-save'));

    expect(rig.worn.showing(Brightness.dark).name, 'In use, renamed');
    expect(rig.container.read(myThemesProvider), hasLength(1));
  });

  testWidgets('a copy keeps a picture of its own, and removing it from the '
      'theme lets it go', (tester) async {
    final rig = ThemesRig();
    await rig.open(
      tester,
      page: 'editor',
      seed: ThemeEditorSeed(
        ShippedThemes.dusk.copyWith(name: 'Dusk copy'),
        picture: const OfficialPicture('dusk'),
      ),
    );
    await decode(tester);
    await tapIn(tester, byKey('theme-editor-save'));
    final own = rig.container.read(myThemesProvider).single;
    expect(rig.pictures.pictures[own.picture], forestPicture);
    expect(
      rig.worn.showing(Brightness.dark).picture,
      KeptPicture(own.picture!),
    );

    await tapIn(tester, byKey('theme-menu-mine:${own.id}'));
    await tester.tap(find.text('Edit'));
    await settle(tester);
    await decode(tester);
    await tapIn(tester, find.byKey(ThemePictureCard.rowKey));
    await tester.tap(find.text('None'));
    await settle(tester);
    expect(find.byKey(ThemePictureCard.fadeSliderKey), findsNothing);
    await tapIn(tester, byKey('theme-editor-save'));
    expect(rig.container.read(myThemesProvider).single.picture, isNull);
    expect(rig.pictures.pictures, isEmpty);
    expect(rig.worn.showing(Brightness.dark).picture, isNull);
  });

  testWidgets('at a laptop every way out asks before changes are lost', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.open(tester, page: 'editor');
    await _rename(tester, 'Changed');
    final ways = <String, Future<void> Function()>{
      'back': () => tapIn(tester, find.byTooltip('Back')),
      'discard': () => tapIn(tester, byKey('theme-editor-discard')),
      'close': () => tapIn(tester, find.byTooltip('Close settings')),
      'nav': () => tapIn(tester, find.text('Other')),
      'escape': () async {
        await tapIn(tester, byKey('theme-editor-name'));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle(tester);
      },
      'scrim': () async {
        await tester.tapAt(const Offset(20, 20));
        await settle(tester);
      },
      'system back': () async {
        await tester.binding.handlePopRoute();
        await settle(tester);
      },
      'search': () async {
        await tester.enterText(byKey('settings-search'), 'Other setting');
        await settle(tester);
        await tapIn(
          tester,
          find.byKey(const ValueKey('settings-result-other-Other setting')),
        );
      },
    };
    for (final MapEntry(key: way, value: leave) in ways.entries) {
      await leave();
      _expectAsked(way);
      await _keepEditing(tester, way);
    }

    await tapIn(tester, find.byTooltip('Back'));
    await tapIn(tester, byKey('theme-editor-confirm'));
    _expectThemes();
  });

  testWidgets('on a phone back and system back ask before changes are lost', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.open(tester, page: 'editor', size: phone);
    await _rename(tester, 'Changed');

    await tapIn(tester, find.byTooltip('Back'));
    _expectAsked('back');
    await _keepEditing(tester, 'back');
    await tester.binding.handlePopRoute();
    await settle(tester);
    _expectAsked('system back');
    await tapIn(tester, byKey('theme-editor-confirm'));
    expect(byKey('theme-editor-preview'), findsNothing);
  });

  testWidgets('a clean editor leaves without asking', (tester) async {
    final rig = ThemesRig();
    await rig.open(tester, page: 'editor');

    await tapIn(tester, find.byTooltip('Back'));
    expect(byKey('theme-editor-confirm'), findsNothing);
    _expectThemes();

    await tapIn(tester, find.byTooltip('Close settings'));
    expect(byKey('app-behind').hitTestable(), findsOneWidget);
  });

  testWidgets('on a phone a colour opens a titled sheet and Cancel reverts', (
    tester,
  ) async {
    final rig = ThemesRig();
    await rig.open(tester, page: 'editor', size: phone);
    final before = themeBases['dark']!.accent;

    await tapIn(tester, byKey('theme-main-accent'));
    expect(find.widgetWithText(AppSheetHeader, 'Accent'), findsOneWidget);
    expect(
      find.text(
        'Also sets Accent fill, Accent ring and Focus ring until you change '
        'them.',
      ),
      findsOneWidget,
    );
    await tester.enterText(find.byKey(AppColourPicker.hexFieldKey), '#FFB000');
    await tester.pump();
    expect(stageAccent(tester), const Color(0xFFFFB000));

    await tapIn(tester, find.text('Cancel'));
    expect(stageAccent(tester), before);
    expect(saveEnabled(tester), isTrue);
  });
}

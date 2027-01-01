// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space default: any theme in one step, a shipped one as a copy members
/// never see twice, nothing left behind when it goes wrong or is replaced.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/permissions.dart' show Perm;
import 'package:slimm_app/src/features/settings/providers/official_themes.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery_actions.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/providers/theme_store.dart';
import 'package:slimm_app/src/features/settings/widgets/default_theme_section.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'themes_fake_space.dart';
import 'themes_rig.dart';

ThemesRig _rig({List<Map<String, dynamic>>? themes, String? defaultId}) =>
    ThemesRig(
      space: FakeThemeSpace(
        permissions: Perm.manageServer,
        themes: themes,
        defaultId: defaultId,
      ),
    );

Future<ThemeGallery> _gallery(ThemesRig rig) async {
  rig.container.listen(themeGalleryProvider, (_, _) {});
  await rig.container.read(officialThemesProvider.future);
  await rig.container.read(spaceThemesProvider.future);
  await pumpEventQueue();
  return rig.container.read(themeGalleryProvider);
}

Future<ThemeEntry> _entry(ThemesRig rig, String name) async =>
    (await _gallery(rig)).all.firstWhere((e) => e.name == name);

ThemeGalleryActions _actions(ThemesRig rig) {
  addTearDown(rig.container.dispose);
  rig.container.listen(themeGalleryStatusProvider, (_, _) {});
  return ThemeGalleryActions(rig.container);
}

String? _error(ThemesRig rig) =>
    rig.container.read(themeGalleryStatusProvider).error?.message;

final _placed = ShippedThemes.dusk.copyWith(
  picture: treatment.copyWith(
    focus: const Offset(0.2, 0.5),
    panelDim: 0.9,
    fade: 0.4,
  ),
);

void main() {
  testWidgets('a shipped theme becomes the default in one step, with its '
      'picture, and shows once', (tester) async {
    final rig = _rig();
    final actions = _actions(rig);
    await tester.runAsync(() async {
      await actions.setDefault(await _entry(rig, 'Dusk'));
      expect(_error(rig), isNull);
      expect(rig.space.changes, [
        'POST /space/themes',
        'PUT /space/default-theme',
      ]);
      final file = parseThemeJson(rig.space.posted).document!;
      expect(file.author, 'slim-m');
      expect(file.picture!.data, forestPicture);

      final gallery = await _gallery(rig);
      expect(gallery.space, isEmpty);
      expect(gallery.spaceDefault!.name, 'Dusk');
    });
  });

  for (final keeps in [true, false]) {
    testWidgets('a server that ${keeps ? 'keeps' : 'does not know'} where a '
        'picture sits', (tester) async {
      final rig = _rig()..space.keepsPlacement = keeps;
      final actions = _actions(rig);
      await tester.runAsync(() async {
        final dusk = await _entry(rig, 'Dusk');
        final placed = ThemeEntry(
          kind: dusk.kind,
          name: dusk.name,
          slot: ThemeSlot(
            source: dusk.slot!.source,
            document: _placed,
            picture: dusk.slot!.picture,
          ),
          copyable: _placed,
        );
        await actions.setDefault(placed);
      });
      expect(_error(rig), isNull);
      final sent = parseThemeJson(rig.space.posted).document!.picture!;
      expect((sent.panelDim, sent.fade), keeps ? (0.9, 0.4) : (null, 0.0));
      expect(sent.data, forestPicture);
      expect(rig.toasts, [
        if (!keeps)
          'This Space shows the theme without its fade and picture position.',
      ]);
    });
  }

  testWidgets('the next default takes the shipped copy away', (tester) async {
    final rig = _rig(themes: [shared('t1', themeDoc('Pine'))]);
    final actions = _actions(rig);
    await tester.runAsync(() async {
      await actions.setDefault(await _entry(rig, 'Forest'));
      expect(rig.space.themes, hasLength(2));
      await actions.setDefault(await _entry(rig, 'Pine'));
      expect(rig.space.themes.map((t) => t['name']), ['Pine']);
      expect(rig.space.defaultId, 't1');

      await actions.setDefault(null);
      expect(rig.space.defaultId, isNull);
      expect(rig.space.themes.map((t) => t['name']), [
        'Pine',
      ], reason: "a member's theme is never taken away with it");
    });
  });

  testWidgets('stopping to follow a shipped default wears the shipped one', (
    tester,
  ) async {
    final rig = _rig();
    final actions = _actions(rig);
    await tester.runAsync(() async {
      await actions.setDefault(await _entry(rig, 'Dusk'));
      final copy = (await _gallery(rig)).spaceDefault!.spaceId!;
      final theme = (await rig.container.read(
        spaceThemesProvider.future,
      )).themes.single;
      await rig.container
          .read(spaceDefaultSlotProvider.notifier)
          .set(slotOfSpace(theme));
      await actions.follow(true);
      expect(rig.worn.followed!.source, SpaceThemeSource(copy));

      await actions.follow(false);
      expect(rig.worn.followed, isNull);
      expect(rig.selection.dark.source, const OfficialThemeSource('dusk'));

      await actions.setDefault(null);
      expect(rig.space.themes, isEmpty);
      final gallery = await _gallery(rig);
      expect(gallery.unsaved, isEmpty);
    });
  });

  testWidgets('a default that is refused leaves no copy', (tester) async {
    final rig = _rig()..space.refusesDefault = true;
    final actions = _actions(rig);
    await tester.runAsync(() async {
      await actions.setDefault(await _entry(rig, 'Forest'));
    });
    expect(rig.space.themes, isEmpty);
    expect(_error(rig), isNotNull);
  });

  testWidgets('a full Space says so and changes nothing', (tester) async {
    final rig = _rig(themes: [shared('t1', themeDoc('Pine'))], defaultId: 't1')
      ..space.refusesShare = jsonHttpResponse({
        'error': 'this Space is at its theme limit',
      }, 409);
    final actions = _actions(rig);
    await tester.runAsync(() async {
      await actions.setDefault(await _entry(rig, 'Forest'));
    });
    expect(_error(rig), contains('theme limit'));
    expect(rig.space.defaultId, 't1');
  });

  testWidgets('Space settings names the default and opens the page to pick '
      'one, None first', (tester) async {
    final rig = _rig(themes: [shared('t1', themeDoc('Pine'))], defaultId: 't1');
    await rig.open(tester, page: 'space');
    final row = find.byKey(DefaultThemeSection.rowKey);
    expect(
      find.descendant(of: row, matching: find.text('Pine')),
      findsOneWidget,
    );

    await tapIn(tester, row);
    expect(find.text('Default theme'), findsOneWidget);
    expect(byKey('theme-try'), findsNothing);
    expect(byKey('theme-new'), findsNothing);
    expect(byKey('theme-follow'), findsNothing);
    final before = rig.selection;

    await tapIn(tester, themeTile('builtin:forest'));
    expect(rig.space.defaultId, isNot('t1'));
    expect(rig.selection, same(before), reason: 'picking does not wear it');

    await tester.drag(byKey('themes-page-list'), const Offset(0, 4000));
    await settle(tester);
    await tapIn(tester, byKey('theme-default-none'));
    expect(rig.space.defaultId, isNull);
    await tapIn(tester, find.byTooltip('Back to Name and look'));
    expect(
      find.descendant(of: row, matching: find.text('None')),
      findsOneWidget,
    );
  });
}

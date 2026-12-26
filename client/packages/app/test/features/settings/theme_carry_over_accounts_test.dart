// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Several Spaces start side by side after the update, each with its own old
/// theme and one background between them: every one keeps the picture, over
/// every later start, whatever is deleted in another.
library;

import 'dart:ui' show Brightness;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/background/providers/background_image_store.dart';
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_server_moves.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/resolved_theme.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_store_actions.dart';
import 'package:slimm_app/src/providers/space_scoped_preferences.dart';
import 'package:slimm_app/src/providers/startup_restores.dart';
import 'package:slimm_app/src/features/settings/providers/theme_carry_over_accounts.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';

import 'theme_carry_over_harness.dart';
import 'themes_fake_space.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (themes, names) in [
    (['forest', 'trueBlack'], ['My Forest', 'My True black']),
    (
      ['forest', 'softDark', 'trueBlack'],
      ['My Forest', 'My Soft dark', 'My True black'],
    ),
  ]) {
    test(
      '${themes.length} accounts keep the picture over two starts',
      () async {
        final device = await oldDevice(themes);
        await device.signIn([for (var i = 0; i < themes.length; i++) i]);
        for (final when in ['on the first start', 'on the second start']) {
          await device.launch();
          for (final (i, name) in names.indexed) {
            expectCarried(device[i], name, when);
          }
          final prefs = await SharedPreferences.getInstance();
          final mine = decodeMyThemes(prefs.getString(myThemesKey));
          expect(
            mine.map((t) => t.document.name),
            unorderedEquals(names),
            reason: when,
          );
          device.quit();
        }
      },
    );
  }

  test('a theme saved in one Space keeps those another one carried', () async {
    final pictures = await storeOldSettings(['forest', 'trueBlack']);
    final a = startSpace(0, pictures);
    final b = startSpace(1, pictures);
    await restoreStartupPreferences(a);
    await restoreStartupPreferences(b);
    await a.read(myThemesProvider.notifier).save(themeDoc('New'));
    expect(
      a.read(myThemesProvider).map((t) => t.document.name),
      unorderedEquals(['My Forest', 'My True black', 'New']),
    );
  });

  test(
    'deleting a carried theme leaves it to the Space that wears it',
    () async {
      final pictures = await storeOldSettings(['forest', 'forest', 'forest']);
      final a = startSpace(0, pictures);
      final b = startSpace(1, pictures);
      await Future.wait([
        restoreStartupPreferences(a),
        restoreStartupPreferences(b),
      ]);
      final own = a.read(myThemesProvider).single;
      await wearTheme(a, const ThemeSlot.plainDark());
      await deleteOwn(a, own);
      expect(a.read(myThemesProvider), isEmpty);

      final again = startSpace(1, pictures);
      await restoreStartupPreferences(again);
      expectCarried(again, 'My Forest', 'after the other Space deleted it');
      final late = startSpace(2, pictures);
      await restoreStartupPreferences(late);
      expectCarried(late, 'My Forest', 'in a Space that starts only now');
      expect(late.read(myThemesProvider), isEmpty);
      expect(
        pictures.pictures[legacyBackgroundName],
        forestPicture,
        reason: 'an older version of the app still looks for it',
      );
    },
  );

  /// Space 0 took the old picture off, in the first start of this version.
  Future<CarryOverDevice> gaveUp(List<String> themes) async {
    final device = await oldDevice(themes);
    await device.signIn([0]);
    await device.launch();
    await wearTheme(device[0], const ThemeSlot.plainDark());
    await deleteOwn(device[0], device[0].read(myThemesProvider).single);
    device.quit();
    return device;
  }

  test('a Space joined later starts without the old picture', () async {
    final device = await gaveUp(['forest']);
    await device.signIn([0, 1]);
    for (var start = 0; start < 2; start++) {
      await device.launch();
      for (final kind in Brightness.values) {
        final slot = device[1].read(wornThemeProvider).showing(kind);
        expect(slot.picture, isNull);
      }
      expect(device[1].read(myThemesProvider), isEmpty);
      device.quit();
    }

    await device.launch();
    final pine = ThemeSlot(
      source: const SpaceThemeSource('t1'),
      document: themeDoc('Pine'),
    );
    await device[1].read(spaceDefaultSlotProvider.notifier).set(pine);
    expect(device[1].read(wornThemeProvider).followed?.name, 'Pine');
    device.quit();
    await device.launch();
    expect(
      wornDark(device[1]).name,
      'Pine',
      reason: "a new member gets the Space's default",
    );
    device.quit();
  });

  test('the first Space ever joined starts without it too', () async {
    final device = await oldDevice([]);
    await device.signIn([]);
    await device.launch();
    device.quit();
    await device.signIn([0]);
    await device.launch();
    expect(wornDark(device[0]).picture, isNull);
    expect(device[0].read(themeSelectionProvider).following, isTrue);
    device.quit();
  });

  test('a Space signed out at the update still has its turn, once', () async {
    final device = await gaveUp(['forest', 'trueBlack']);
    await device.signIn([0, 1]);
    await device.launch();
    expectCarried(device[1], 'My True black', 'when it comes back');
    expect(wornDark(device[0]).picture, isNull);
    device.quit();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(carryOverAccountsKey), isEmpty);
    await prefs.remove(spaceScopedKey(originOfSpace(1), themeSelectionKey));
    await device.launch();
    expect(wornDark(device[1]).picture, isNull);
    device.quit();
  });

  test('a server that moved after the update keeps its turn', () async {
    final MapEntry(key: before, value: after) = movedServers.entries.first;
    SharedPreferences.setMockInitialValues({
      carryOverAccountsKey: [before],
    });
    final prefs = await SharedPreferences.getInstance();
    final now = originOf(after);
    expect(await mayCarryOver(prefs, now, const []), isTrue);
    await endCarryOver(prefs, now);
    expect(await mayCarryOver(prefs, now, const []), isFalse);
  });

  for (final (name, damage) in <(String, Object?)>[
    ('missing', null),
    ('damaged', 'not a list'),
  ]) {
    test('a $name note changes no Space that has chosen', () async {
      final device = await gaveUp(['forest', 'trueBlack']);
      final prefs = await SharedPreferences.getInstance();
      SharedPreferences.setMockInitialValues({
        for (final key in prefs.getKeys())
          if (key != carryOverAccountsKey) key: prefs.get(key)!,
        carryOverAccountsKey: ?damage,
      });
      await device.signIn([0, 1]);
      await device.launch();
      expect(wornDark(device[0]).source, const ThemeSlot.plainDark().source);
      expect(wornDark(device[0]).picture, isNull);
      expectCarried(device[1], 'My True black', 'as it never had its turn');
      device.quit();
    });
  }
}

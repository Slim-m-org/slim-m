// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A device as an older version left it, one background and a theme per Space,
/// started again and again by the app's own account host.
library;

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_host.dart';
import 'package:slimm_app/src/features/accounts/providers/account_providers.dart';
import 'package:slimm_app/src/features/accounts/providers/account_restore.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/accounts/providers/account_store.dart';
import 'package:slimm_app/src/features/background/providers/background_image_store.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/resolved_theme.dart';
import 'package:slimm_app/src/features/settings/providers/theme_carry_over.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery.dart';
import 'package:slimm_app/src/features/settings/providers/theme_gallery_actions.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/space_scoped_preferences.dart';
import 'package:slimm_app/src/providers/startup_restores.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_sync.dart';
import '../../support/fake_voice.dart';
import '../accounts/account_host_harness.dart' show sessionJson;
import 'themes_fake_space.dart';

const oldBackground = <String, Object>{
  oldBackgroundKey: true,
  oldBackgroundDimKey: 0.8,
};

String originOfSpace(int i) => 'https://s$i.example';

/// An older version's settings: one background, [themes] one per Space.
Future<MemoryBackgroundImageStore> storeOldSettings(List<String> themes) async {
  SharedPreferences.setMockInitialValues({
    ...oldBackground,
    for (final (i, theme) in themes.indexed)
      spaceScopedKey(originOfSpace(i), themeChoiceKey): theme,
  });
  final pictures = MemoryBackgroundImageStore();
  await pictures.write(legacyBackgroundName, forestPicture);
  return pictures;
}

ThemeSlot wornDark(ProviderContainer c) =>
    c.read(wornThemeProvider).showing(Brightness.dark);

void expectCarried(ProviderContainer c, String name, String when) {
  final worn = wornDark(c);
  expect(worn.name, name, reason: when);
  expect(
    worn.picture,
    const KeptPicture(legacyBackgroundName),
    reason: '$name $when',
  );
  expect(worn.treatment!.dim, 0.8, reason: '$name $when');
}

ProviderContainer startSpace(int i, BackgroundImageStore pictures) {
  final container = ProviderContainer(
    overrides: [
      backgroundImageStoreProvider.overrideWithValue(pictures),
      accountSlotProvider.overrideWithValue(
        AccountSlot(
          account: Account.forServer(Uri.parse(originOfSpace(i))),
          chooseServer: (_, _) => throw StateError('already filed'),
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// The device over several starts: what it stores stays, the app does not.
class CarryOverDevice {
  CarryOverDevice(this.pictures);

  final MemoryBackgroundImageStore pictures;
  final _keys = InMemoryKeyStore();
  late final _store = AccountStore(_keys);
  late AccountHost _host;
  var _accounts = <Account>[];

  /// Files the Spaces numbered [spaces] as the accounts, all signed in.
  Future<void> signIn(List<int> spaces) async {
    _accounts = [
      for (final i in spaces)
        Account.forServer(
          Uri.parse(originOfSpace(i)),
          dbFile: 'slimm-$i.sqlite',
        ),
    ];
    await _store.save(
      AccountIndex(
        accounts: _accounts,
        activeOrigin: _accounts.firstOrNull?.origin,
      ),
    );
    for (final account in _accounts) {
      await _store.writeSession(account, sessionJson('ann'));
    }
  }

  ProviderContainer operator [](int space) => _host.accounts
      .firstWhere((r) => r.account!.origin == originOfSpace(space))
      .container;

  /// Starts the app and waits until every account has read its settings.
  Future<void> launch() async {
    final started = <String>{};
    late final AccountHost host;
    host = AccountHost(
      store: _store,
      createContainer: (slot) => ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(_keys),
          accountSlotProvider.overrideWithValue(slot),
          databaseProvider.overrideWith((ref) {
            final db = SlimmDatabase(NativeDatabase.memory());
            ref.onDispose(db.close);
            return db;
          }),
          accountHostProvider.overrideWith((ref) => host),
          backgroundImageStoreProvider.overrideWithValue(pictures),
          liveEventsProvider.overrideWithValue(const Stream.empty()),
          syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
          voiceControllerProvider.overrideWith(
            (ref) => FakeVoiceController(ref),
          ),
        ],
      ),
      startServices: (r) async {
        await restoreStartupPreferences(r.container);
        started.add(r.account!.origin);
      },
      onActivate: (r) => resyncSharedPreferences(r.container),
      readSession: (r) => restoreAccountSession(_store, r),
      signOutRuntime: (r, {deleteTrial = false}) async => true,
    );
    _host = host;
    final first = host.createFirst();
    await host.start();
    await restoreStartupPreferences(first);
    while (started.length < _accounts.length - 1) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  void quit() {
    for (final runtime in [..._host.accounts]) {
      runtime.container.dispose();
    }
    _host.dispose();
  }
}

/// A device with [themes], one per Space.
Future<CarryOverDevice> oldDevice(List<String> themes) async =>
    CarryOverDevice(await storeOldSettings(themes));

/// Deletes own theme [own] in the Space [container] serves.
Future<void> deleteOwn(ProviderContainer container, MyTheme own) async {
  final status = container.listen(themeGalleryStatusProvider, (_, _) {});
  await ThemeGalleryActions(container).delete(
    ThemeEntry(
      kind: ThemeKind.mine,
      name: own.document.name,
      slot: slotOfMine(own),
    ),
  );
  expect(status.read().error, isNull);
  status.close();
}

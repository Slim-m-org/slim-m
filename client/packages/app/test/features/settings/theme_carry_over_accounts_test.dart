// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Several Spaces start side by side after the update, each with its own old
/// theme and one background between them: every one keeps the picture, over
/// every later start, whatever is deleted in another.
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_databases.dart';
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
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_store_actions.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/space_scoped_preferences.dart';
import 'package:slimm_app/src/providers/startup_restores.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_sync.dart';
import '../../support/fake_voice.dart';
import '../accounts/account_host_harness.dart' show sessionJson;
import 'themes_fake_space.dart';

const _background = <String, Object>{
  oldBackgroundKey: true,
  oldBackgroundDimKey: 0.8,
};

String _origin(int i) => 'https://s$i.example';

/// An older version's settings: one background, [themes] one per Space.
Future<MemoryBackgroundImageStore> _stored(List<String> themes) async {
  SharedPreferences.setMockInitialValues({
    ..._background,
    for (final (i, theme) in themes.indexed)
      spaceScopedKey(_origin(i), themeChoiceKey): theme,
  });
  final pictures = MemoryBackgroundImageStore();
  await pictures.write(legacyBackgroundName, forestPicture);
  return pictures;
}

ThemeSlot _worn(ProviderContainer c) =>
    c.read(wornThemeProvider).showing(Brightness.dark);

void _expectCarried(ProviderContainer c, String name, String when) {
  final worn = _worn(c);
  expect(worn.name, name, reason: when);
  expect(
    worn.picture,
    const KeptPicture(legacyBackgroundName),
    reason: '$name $when',
  );
  expect(worn.treatment!.dim, 0.8, reason: '$name $when');
}

ProviderContainer _space(int i, BackgroundImageStore pictures) {
  final container = ProviderContainer(
    overrides: [
      backgroundImageStoreProvider.overrideWithValue(pictures),
      accountSlotProvider.overrideWithValue(
        AccountSlot(
          account: Account.forServer(Uri.parse(_origin(i))),
          chooseServer: (_, _) => throw StateError('already filed'),
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Starts the app's own host over [accounts] and waits until each has read
/// its settings.
Future<(AccountHost, List<ProviderContainer>)> _launch(
  AccountStore store,
  InMemoryKeyStore keys,
  List<Account> accounts,
  BackgroundImageStore pictures,
) async {
  final started = <String>{};
  late final AccountHost host;
  host = AccountHost(
    store: store,
    databases: AccountDatabases(store: store),
    createContainer: (slot) => ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(keys),
        accountSlotProvider.overrideWithValue(slot),
        accountHostProvider.overrideWith((ref) => host),
        backgroundImageStoreProvider.overrideWithValue(pictures),
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
        voiceControllerProvider.overrideWith((ref) => FakeVoiceController(ref)),
      ],
    ),
    startServices: (r) async {
      await restoreStartupPreferences(r.container);
      started.add(r.account!.origin);
    },
    onActivate: (r) => resyncSharedPreferences(r.container),
    readSession: (r) => restoreAccountSession(store, r),
    signOutRuntime: (r, {deleteTrial = false}) async {},
  );
  final first = host.createFirst();
  await host.start();
  await restoreStartupPreferences(first);
  while (started.length < accounts.length - 1) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  return (
    host,
    [
      for (final a in accounts)
        host.accounts.firstWhere((r) => r.account == a).container,
    ],
  );
}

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
        final pictures = await _stored(themes);
        final dir = await Directory.systemTemp.createTemp('carry-over');
        addTearDown(() => dir.delete(recursive: true));
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const paths = MethodChannel('plugins.flutter.io/path_provider');
        messenger.setMockMethodCallHandler(paths, (_) async => dir.path);
        addTearDown(() => messenger.setMockMethodCallHandler(paths, null));

        final keys = InMemoryKeyStore();
        final store = AccountStore(keys);
        final accounts = [
          for (var i = 0; i < themes.length; i++)
            Account.forServer(Uri.parse(_origin(i)), dbFile: 'slimm-$i.sqlite'),
        ];
        await store.save(
          AccountIndex(accounts: accounts, activeOrigin: accounts.first.origin),
        );
        for (final account in accounts) {
          await store.writeSession(account, sessionJson('ann'));
        }

        for (final when in ['on the first start', 'on the second start']) {
          final (host, containers) = await _launch(
            store,
            keys,
            accounts,
            pictures,
          );
          for (final (i, container) in containers.indexed) {
            _expectCarried(container, names[i], when);
          }
          final prefs = await SharedPreferences.getInstance();
          final mine = decodeMyThemes(prefs.getString(myThemesKey));
          expect(
            mine.map((t) => t.document.name),
            unorderedEquals(names),
            reason: when,
          );
          for (final runtime in [...host.accounts]) {
            runtime.container.dispose();
          }
          host.dispose();
        }
      },
    );
  }

  test('a theme saved in one Space keeps those another one carried', () async {
    final pictures = await _stored(['forest', 'trueBlack']);
    final a = _space(0, pictures);
    final b = _space(1, pictures);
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
      final pictures = await _stored(['forest', 'forest', 'forest']);
      final a = _space(0, pictures);
      final b = _space(1, pictures);
      await Future.wait([
        restoreStartupPreferences(a),
        restoreStartupPreferences(b),
      ]);
      final own = a.read(myThemesProvider).single;
      await wearTheme(a, const ThemeSlot.plainDark());
      a.listen(themeGalleryStatusProvider, (_, _) {});
      await ThemeGalleryActions(a).delete(
        ThemeEntry(
          kind: ThemeKind.mine,
          name: own.document.name,
          slot: slotOfMine(own),
        ),
      );
      expect(a.read(myThemesProvider), isEmpty);

      final again = _space(1, pictures);
      await restoreStartupPreferences(again);
      _expectCarried(again, 'My Forest', 'after the other Space deleted it');
      final late = _space(2, pictures);
      await restoreStartupPreferences(late);
      _expectCarried(late, 'My Forest', 'in a Space that starts only now');
      expect(late.read(myThemesProvider), isEmpty);
      expect(
        pictures.pictures[legacyBackgroundName],
        forestPicture,
        reason: 'an older version of the app still looks for it',
      );
    },
  );

  test('nothing is written for every Space before one is chosen', () async {
    final pictures = await _stored([]);
    final container = ProviderContainer(
      overrides: [
        backgroundImageStoreProvider.overrideWithValue(pictures),
        accountSlotProvider.overrideWithValue(
          AccountSlot(chooseServer: (_, _) => throw StateError('none chosen')),
        ),
      ],
    );
    addTearDown(container.dispose);
    await restoreStartupPreferences(container);
    expect(
      container.read(themeSelectionProvider).dark.picture,
      const KeptPicture(legacyBackgroundName),
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(themeSelectionKey), isNull);
    expect(prefs.getStringList(carriedThemesKey), isNull);
    expect(prefs.getString(myThemesKey), isNull);
  });
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The lock screen names the call after the channel, follows a rename, and hides it with message text.
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/dm_call.dart';
import 'package:slimm_app/src/features/voice/providers/other_audio_setting.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';

api.Channel _channel(String name) =>
    api.Channel(id: 'c1', name: name, kind: 'voice', createdAt: 0);

final _refProvider = Provider((ref) => ref);
final _showsText = StateProvider<bool>((ref) => true);

void main() {
  late MessageStore store;
  late ProviderContainer container;

  setUp(() async {
    final db = SlimmDatabase(NativeDatabase.memory());
    store = MessageStore(db);
    await store.upsertChannels([_channel('lounge')]);
    container = ProviderContainer(
      overrides: [
        storeProvider.overrideWith((ref) async => store),
        otherAudioSettingAvailableProvider.overrideWithValue(true),
        callTitleShowsChannelProvider.overrideWith(
          (ref) => ref.watch(_showsText),
        ),
      ],
    );
    await container.read(storeProvider.future);
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  });

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 50));

  test('the call is named after the channel and follows a rename', () async {
    final titles = <String>[];
    final stop = watchCallTitle(container.read(_refProvider), 'c1', titles.add);
    addTearDown(stop);
    await settle();

    await store.upsertChannels([_channel('lounge 2')]);
    await settle();

    expect(titles.last, 'lounge 2');
    expect(titles, contains('lounge'));
  });

  test('a channel with no name reads as a plain voice call', () async {
    await store.upsertChannels([_channel('  ')]);
    final titles = <String>[];
    final stop = watchCallTitle(container.read(_refProvider), 'c1', titles.add);
    addTearDown(stop);
    await settle();

    expect(titles.last, 'Voice call');
  });

  test(
    'hiding message text on the lock screen hides the channel name too',
    () async {
      container.read(_showsText.notifier).state = false;
      final titles = <String>[];
      final stop = watchCallTitle(
        container.read(_refProvider),
        'c1',
        titles.add,
      );
      addTearDown(stop);
      await settle();
      expect(titles, everyElement('Voice call'));

      container.read(_showsText.notifier).state = true;
      await settle();
      expect(titles.last, 'lounge');

      container.read(_showsText.notifier).state = false;
      await settle();
      expect(titles.last, 'Voice call');
    },
  );

  test('stopping the watch stops the titles', () async {
    final titles = <String>[];
    watchCallTitle(container.read(_refProvider), 'c1', titles.add)();
    final heard = titles.length;

    await store.upsertChannels([_channel('renamed')]);
    await settle();

    expect(titles, hasLength(heard));
  });

  test(
    'with no store yet the call has a plain name and nothing to wait for',
    () {
      final bare = ProviderContainer(
        overrides: [
          storeProvider.overrideWith((ref) => Completer<MessageStore>().future),
          otherAudioSettingAvailableProvider.overrideWithValue(true),
        ],
      );
      addTearDown(bare.dispose);
      final titles = <String>[];

      watchCallTitle(bare.read(_refProvider), 'c1', titles.add)();

      expect(titles, ['Voice call']);
    },
  );
}

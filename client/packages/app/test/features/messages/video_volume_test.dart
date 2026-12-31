// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The level and mute that videos in messages share, as stored on the device.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/messages/providers/video_volume.dart';
import 'package:slimm_app/src/providers/providers.dart';

Future<ProviderContainer> _start([Map<String, Object>? stored]) async {
  if (stored != null) SharedPreferences.setMockInitialValues(stored);
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await container.read(preferencesProvider.future);
  return container;
}

void main() {
  test('starts full, and at what was stored after that', () async {
    final fresh = await _start({});
    expect(fresh.read(videoVolumeProvider), const VideoVolume());

    await fresh.read(videoVolumeProvider.notifier).settle(35);
    final again = await _start();
    expect(again.read(videoVolumeProvider), const VideoVolume(level: 35));
  });

  test('a mute is kept over a restart, with the level behind it', () async {
    final first = await _start({});
    await first.read(videoVolumeProvider.notifier).settle(35);
    await first.read(videoVolumeProvider.notifier).toggleMute();

    final again = await _start();
    expect(again.read(videoVolumeProvider).heard, 0);
    await again.read(videoVolumeProvider.notifier).toggleMute();
    expect(again.read(videoVolumeProvider).heard, 35);
  });

  test('a slider pulled to nothing mutes and keeps the level it had', () async {
    final container = await _start({});
    final volume = container.read(videoVolumeProvider.notifier);
    await volume.settle(60);
    for (final passed in [40.0, 12.0, 1.0]) {
      volume.drag(passed);
    }
    await volume.settle(0);
    expect(container.read(videoVolumeProvider).heard, 0);
    await volume.toggleMute();
    expect(container.read(videoVolumeProvider).heard, 60);
  });

  test('moving the slider while muted is heard', () async {
    final container = await _start({});
    final volume = container.read(videoVolumeProvider.notifier);
    await volume.toggleMute();
    volume.drag(20);
    expect(container.read(videoVolumeProvider).heard, 20);
  });

  test('a Space opened before picks the change up on restore', () async {
    final other = await _start({});
    expect(other.read(videoVolumeProvider).heard, 100);
    final here = ProviderContainer();
    addTearDown(here.dispose);
    await here.read(preferencesProvider.future);
    await here.read(videoVolumeProvider.notifier).settle(25);

    await other.read(videoVolumeProvider.notifier).restore();
    expect(other.read(videoVolumeProvider).heard, 25);
  });

  for (final bad in <Object>[0.0, -3.0, 400.0, 'loud']) {
    test('a stored level of $bad is not used', () async {
      final container = await _start({videoVolumeKey: bad});
      expect(container.read(videoVolumeProvider).heard, 100);
    });
  }
}

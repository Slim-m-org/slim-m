// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The player for media that comes through a `LocalMediaRelay`.
library;

import 'dart:async';

import 'package:media_kit/media_kit.dart';

import 'relay_address.dart';

const _options = {
  // An `http_proxy` in the environment must not catch the local address; any value that is no address means direct.
  'http-proxy': 'none',
  // A file may not name further files or addresses to load.
  'access-references': 'no',
  // A file mpv cannot play is reported, not passed to an outside downloader.
  'ytdl': 'no',
};

/// Builds a [Player] that only ever reads the one address it is opened with.
Player createRelayPlayer() {
  final player = Player(
    configuration: const PlayerConfiguration(
      // The same rule as `access-references`, for what FFmpeg opens by itself.
      protocolWhitelist: ['none'],
    ),
  );
  if (player.platform case final NativePlayer native) {
    // The web build sees a stub without these members.
    final mpv = native as dynamic;
    final ready = Future.wait([
      for (final MapEntry(:key, :value) in _options.entries)
        mpv.setProperty(key, value) as Future<void>,
    ]);
    (mpv.onLoadHooks as List<Future<void> Function()>).add(() async {
      await ready;
      final address = relayAddress(await mpv.getProperty('path') as String);
      if (address != null) {
        await mpv.setProperty('stream-open-filename', address);
      }
    });
  }
  return player;
}

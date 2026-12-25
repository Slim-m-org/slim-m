// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The player for media that comes through a `LocalMediaRelay`.
library;

import 'dart:async';

import 'package:media_kit/media_kit.dart';

/// Builds a [Player] that only ever reads the one address it is opened with.
Player createRelayPlayer() {
  final player = Player(
    configuration: const PlayerConfiguration(
      // mpv opens the file itself; this stops a file from naming further addresses to load.
      protocolWhitelist: ['none'],
    ),
  );
  if (player.platform case final NativePlayer native) {
    // An `http_proxy` in the environment must not catch the local address; any value that is no address means direct.
    unawaited((native as dynamic).setProperty('http-proxy', 'none') as Future);
  }
  return player;
}

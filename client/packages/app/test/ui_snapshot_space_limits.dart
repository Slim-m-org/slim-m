// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the fixture server answers for the limits on calls, messages and files.
library;

/// Null for every path that is none of these.
Object? spaceLimitsFixtureBody(String path) => switch (path) {
  '/space/retention' => const {'retention_days': 0},
  '/space/link-previews' => const {'enabled': true},
  '/space/attachment-limit' => const {
    'max_bytes': 100 * 1024 * 1024,
    'server_max_bytes': 2048 * 1024 * 1024,
  },
  '/space/media-compression' => const {
    'enabled': true,
    'extensions': ['jpg', 'jpeg', 'heic', 'png', 'webp'],
    'default_extensions': ['jpg', 'jpeg', 'heic', 'png', 'webp'],
    'supported_extensions': ['jpg', 'jpeg', 'heic', 'png', 'webp', 'tif'],
    'metadata': 'remove_location',
    'keep_original': false,
  },
  '/space/canvas-cap' => const {'object_cap': 20000},
  '/space/screen-share' => const {'max_height': 2160},
  '/space/afk' => const {
    'timeout_minutes': 0,
    'action': 'disconnect',
    'channel_id': null,
  },
  '/space/encrypted-calls' => const {'available': 'all', 'allowed': true},
  '/space/video-limits' => const {'codec': 'auto', 'max_bitrate_kbps': 0},
  '/space/uplink-test' => const {'results': <Object>[]},
  '/space/emoji-limit' => const {'limit': 0},
  _ => null,
};

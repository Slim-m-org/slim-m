// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One member's linked-account picture, copied by the server at link time.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/cache_for.dart';
import '../../../providers/media_disk_caches.dart';
import '../../../providers/providers.dart';
import 'profile_media_fetch.dart';

/// [updatedAt] is the link's `avatar_updated_at`: relinking changes it and
/// so mints a fresh fetch, the same cache key scheme as `avatarBytesProvider`.
typedef LinkedAvatarKey = ({String userId, int updatedAt});

final _recent = FileKeepAliveCache(desktopMb: 4, phoneMb: 2);

/// Null while loading and when the server has no picture after all.
final linkedAvatarBytesProvider = FutureProvider.autoDispose
    .family<Uint8List?, LinkedAvatarKey>((ref, key) {
      final api = ref.watch(apiProvider);
      return _recent.file(
        ref,
        key,
        name: serverScopedKey(
          ref.watch(serverUrlProvider),
          'linked-${key.userId}-${key.updatedAt}',
        ),
        load: () => fetchProfileMedia(
          ref,
          () => api.fetchLinkedDiscordAvatar(key.userId),
          cache: _recent,
          key: key,
          noneMessage: 'No linked picture',
        ),
      );
    });

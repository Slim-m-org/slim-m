// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Fetches and caches one user's avatar bytes.
///
/// Keyed by (userId, avatarUpdatedAt) rather than userId alone: an upload
/// changes the timestamp, which mints a new family key and triggers a fresh
/// fetch with no manual cache invalidation required. In-memory only and
/// `autoDispose` in memory so a long member list evicts what nobody is looking
/// at, with a size-capped disk copy so an eviction or a restart refetches nothing.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/cache_for.dart';
import '../../../providers/media_disk_caches.dart';
import '../../../providers/providers.dart';
import 'avatar_version.dart';
import 'profile_media_fetch.dart';

/// [updatedAt] is the profile's `avatar_updated_at`; callers do not ask for a
/// user whose is null.
typedef AvatarKey = ({String userId, int? updatedAt});

/// Null both while there is genuinely no avatar (a 404) and, transiently,
/// while the fetch is in flight; callers fall back to initials either way.
/// Sized past a member pane and a transcript's worth of authors, so an
/// ordinary switch between two channels evicts nothing.
final _recent = FileKeepAliveCache(desktopMb: 24, phoneMb: 12);

final avatarBytesProvider = FutureProvider.autoDispose
    .family<Uint8List?, AvatarKey>((ref, key) {
      final cache = ref.watch(avatarCacheProvider);
      final diskKey = serverScopedKey(
        ref.watch(serverUrlProvider),
        '${key.userId}-${key.updatedAt}',
      );
      // Held past the last watcher, or a channel switch refetches every face.
      return _recent.file(
        ref,
        key,
        name: diskKey,
        load: () async {
          final cached = await cache.read(diskKey);
          if (cached != null) return cached;
          final api = ref.watch(apiProvider);
          final bytes = await fetchProfileMedia(
            ref,
            () => api.fetchAvatar(key.userId, version: key.updatedAt),
            cache: _recent,
            key: key,
            noneMessage: 'This user has no avatar',
          );
          if (bytes != null) unawaited(cache.write(diskKey, bytes));
          return bytes;
        },
      );
    });

/// A person's picture as it is now, with the version that names it, for a surface that is not a widget; both are null for someone with no avatar, and the bytes alone while the fetch is in flight.
typedef CurrentAvatar = ({int? version, Uint8List? bytes});

final currentAvatarProvider = Provider.autoDispose
    .family<CurrentAvatar, String>((ref, userId) {
      final version = ref.watch(avatarVersionProvider(userId));
      if (version == null) return (version: null, bytes: null);
      final bytes = ref
          .watch(avatarBytesProvider((userId: userId, updatedAt: version)))
          .valueOrNull;
      return (version: version, bytes: bytes);
    });

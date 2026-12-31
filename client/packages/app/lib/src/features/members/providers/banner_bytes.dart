// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Fetches and caches the bytes of one user's profile banner and of the picture
/// on their call tile, keyed by (userId, when it was set) like an avatar so a
/// new upload refetches itself.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/cache_for.dart';
import '../../../providers/media_disk_caches.dart';
import '../../../providers/providers.dart';
import 'profile_media_fetch.dart';

typedef BannerKey = ({String userId, int updatedAt});

final _recent = FileKeepAliveCache(desktopMb: 12, phoneMb: 6);
final _recentTiles = FileKeepAliveCache(desktopMb: 12, phoneMb: 6);

/// Null when the user has no banner (a 404) and while the fetch is in flight.
final bannerBytesProvider = FutureProvider.autoDispose
    .family<Uint8List?, BannerKey>(
      (ref, key) => _cached(
        ref,
        key,
        name: 'banner',
        recent: _recent,
        fetch: (api) => api.fetchBanner,
        noneMessage: 'This user has no banner',
      ),
    );

/// [bannerBytesProvider] for the picture on a call tile.
final callTilePictureBytesProvider = FutureProvider.autoDispose
    .family<Uint8List?, BannerKey>(
      (ref, key) => _cached(
        ref,
        key,
        name: 'call-tile',
        recent: _recentTiles,
        fetch: (api) => api.fetchCallTilePicture,
        noneMessage: 'This user has no call tile picture',
      ),
    );

typedef _Fetch = Future<FetchedBytes> Function(String userId, {int? version});

Future<Uint8List?> _cached(
  Ref ref,
  BannerKey key, {
  required String name,
  required FileKeepAliveCache recent,
  required _Fetch Function(SlimmApi api) fetch,
  required String noneMessage,
}) {
  final cache = ref.watch(avatarCacheProvider);
  final diskKey = serverScopedKey(
    ref.watch(serverUrlProvider),
    '$name-${key.userId}-${key.updatedAt}',
  );
  return recent.file(
    ref,
    key,
    name: diskKey,
    load: () async {
      final cached = await cache.read(diskKey);
      if (cached != null) return cached;
      final api = ref.watch(apiProvider);
      final bytes = await fetchProfileMedia(
        ref,
        () => fetch(api)(key.userId, version: key.updatedAt),
        cache: recent,
        key: key,
        noneMessage: noneMessage,
      );
      if (bytes != null) unawaited(cache.write(diskKey, bytes));
      return bytes;
    },
  );
}

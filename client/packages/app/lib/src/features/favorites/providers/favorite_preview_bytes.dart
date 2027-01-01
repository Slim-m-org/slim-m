// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A GIF favorite's thumbnail, streamed through this deployment's server.
///
/// In memory for the session only, like the search-result thumbnails it sits
/// beside; an attachment favorite draws from the attachment preview cache.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/cache_for.dart';
import '../../../providers/media_disk_caches.dart';
import '../../../providers/providers.dart';

final _recent = FileKeepAliveCache(desktopMb: 24, phoneMb: 12);

final favoritePreviewBytesProvider = FutureProvider.autoDispose
    .family<Uint8List, String>((ref, id) {
      final api = ref.watch(apiProvider);
      return _recent.file(
        ref,
        id,
        name: serverScopedKey(ref.watch(serverUrlProvider), 'favorite-$id'),
        load: () async => (await api.fetchFavoritePreview(id)).bytes,
      );
    });

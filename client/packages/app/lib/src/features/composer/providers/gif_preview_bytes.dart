// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Fetches and caches one GIF search result's thumbnail bytes, streamed
/// through this deployment's own server rather than a client asking the
/// provider's CDN directly.
///
/// In-memory only, per session, the same tradeoff `attachment_bytes.dart`
/// makes: a token expires server-side within minutes anyway, so there is
/// nothing worth persisting past this session.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/cache_for.dart';
import '../../../providers/media_disk_caches.dart';
import '../../../providers/providers.dart';

/// One result grid's worth of thumbnails, generously sized for a full page
/// of search results without holding on to a previous search's images too.
final _recent = FileKeepAliveCache(desktopMb: 24, phoneMb: 12);

/// A result token and the channel the GIF is headed for.
typedef GifPreviewKey = ({String gifId, String? channelId});

final gifPreviewBytesProvider = FutureProvider.autoDispose
    .family<Uint8List, GifPreviewKey>((ref, key) {
      final api = ref.watch(apiProvider);
      final server = ref.watch(serverUrlProvider);
      return _recent.file(
        ref,
        key,
        name: serverScopedKey(server, 'gif-${key.gifId}'),
        load: () async {
          try {
            final fetched = await api.fetchGifPreview(
              key.gifId,
              channelId: key.channelId,
            );
            return fetched.bytes;
          } catch (_) {
            // A cached failure would replay for every later view of this tile.
            _recent.release(key);
            rethrow;
          }
        },
      );
    });

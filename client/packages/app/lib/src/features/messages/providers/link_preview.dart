// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Fetches and caches a pasted URL's unfurled preview, and its image bytes.
///
/// Both no-op when the deployment has not enabled link previews
/// (`Version.linkPreviewsEnabled`), so a disabled server costs nothing: no
/// request, and the transcript renders no card. In-memory only and
/// `autoDispose` on top, with a disk copy (`link_preview_store.dart`) under it
/// so a restart does not refetch every card.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../spotify/spotify_launch.dart';
import '../../../providers/server_info.dart';
import '../../../providers/cache_for.dart';
import '../../../providers/media_disk_caches.dart';
import '../../../providers/providers.dart';
import 'attachment_bytes.dart' show fetchRetrying;
import 'link_preview_store.dart';

/// Held past the last watcher, sized past a transcript pane's worth of
/// linked messages, so an ordinary scroll does not refetch every card.
final _recentPreviews = KeepAliveCache(256);
final _recentImages = FileKeepAliveCache(desktopMb: 16, phoneMb: 8);

/// Links whose preview was refetched for a stale image token, so a token
/// that stays dead (the image really is gone) costs one refetch, not a loop.
/// Follows the API client, so another server or account starts over.
final refreshedStalePreviewsProvider = Provider<Set<String>>((ref) {
  ref.watch(apiProvider);
  return <String>{};
});

/// Null both when the deployment has not enabled link previews and when the
/// URL yielded no usable preview - a caller cannot tell those apart from
/// this alone, but in both cases the answer is the same: render nothing.
final linkPreviewProvider = FutureProvider.autoDispose
    .family<LinkPreview?, String>((ref, url) async {
      _recentPreviews.hold(ref, url);
      final enabled = ref.watch(
        serverInfoProvider.select(
          (info) => info.valueOrNull?.linkPreviewsEnabled ?? false,
        ),
      );
      if (!enabled) return null;
      var disposed = false;
      ref.onDispose(() => disposed = true);
      final api = ref.watch(apiProvider);
      final server = ref.watch(serverUrlProvider);
      final cache = ref.watch(linkPreviewCacheProvider);
      final now = ref.read(linkPreviewClockProvider);
      // A thumbnail that 404ed asked for a fresh preview, so the stored one is skipped.
      final skipStored = ref.read(refreshedStalePreviewsProvider).contains(url);
      final stored = skipStored
          ? null
          : await readStoredLinkPreview(cache, server, url);
      if (stored != null && stored.isFresh(now())) return stored.preview;
      final shown = stored?.preview;
      if (shown != null) {
        unawaited(
          _revalidate(
            fetch: () => api.fetchLinkPreview(url),
            save: (fresh) =>
                writeStoredLinkPreview(cache, server, url, fresh, now()),
            show: (fresh) {
              if (!disposed) ref.state = AsyncData(fresh);
            },
          ),
        );
        return shown;
      }
      final fetched = await fetchRetrying(
        ref,
        () => api.fetchLinkPreview(url),
        isDisposed: () => disposed,
        // A cached failure would replay for every later view of this link.
        onGiveUp: () => _recentPreviews.release(url),
      );
      unawaited(writeStoredLinkPreview(cache, server, url, fetched, now()));
      return fetched;
    });

/// Checks a stored preview that has aged out; a failure keeps what is shown.
Future<void> _revalidate({
  required Future<LinkPreview?> Function() fetch,
  required Future<void> Function(LinkPreview? fresh) save,
  required void Function(LinkPreview? fresh) show,
}) async {
  try {
    final fresh = await fetch();
    await save(fresh);
    show(fresh);
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.net,
      'Could not refresh a stored link preview; keeping the stored one',
      error,
      stack,
    );
  }
}

/// A preview's proxied image bytes, keyed by its `imageToken`. Null on a
/// stale token (a 404), the same fallback `avatarBytesProvider` makes.
final linkPreviewImageBytesProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, token) {
      var disposed = false;
      ref.onDispose(() => disposed = true);
      final api = ref.watch(apiProvider);
      final cache = ref.watch(linkPreviewCacheProvider);
      final key = linkPreviewImageKey(ref.watch(serverUrlProvider), token);
      return _recentImages.file(
        ref,
        token,
        name: key,
        load: () async {
          final stored = await cache.read(key);
          if (stored != null) return stored;
          try {
            final fetched = await fetchRetrying(
              ref,
              () => api.fetchLinkPreviewImage(token),
              isDisposed: () => disposed,
            );
            unawaited(cache.write(key, fetched.bytes));
            return fetched.bytes;
          } on NotFoundException catch (error, stack) {
            AppLog.swallowed(
              LogTag.ui,
              'The link preview image is gone',
              error,
              stack,
            );
            return null;
          } catch (_) {
            // A cached failure would replay for every later view of this image.
            _recentImages.release(token);
            rethrow;
          }
        },
      );
    });

/// Opens a Spotify item from its link preview card; replaced in tests.
final spotifyItemOpenerProvider =
    Provider<Future<bool> Function(SpotifyEntity)>((ref) => openInSpotify);

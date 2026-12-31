// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Disk caches for the byte sources that otherwise refetch after eviction or a
/// restart: avatars, attachment originals (a gif, an opened photo) and link
/// previews.
///
/// Same shape as the preview cache: a no-op by default so a container that
/// never opted in never reaches `path_provider`, and `main.dart` wires the
/// real ones.
library;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/messages/providers/attachment_preview_bytes.dart';
import 'disk_byte_cache.dart';

const avatarCacheBytes = 32 * 1024 * 1024;
const attachmentOriginalCacheBytes = 256 * 1024 * 1024;
const linkPreviewCacheBytes = 64 * 1024 * 1024;

/// Memory lets a large original go first, so the disk takes all but the few
/// that would push out everything else.
const attachmentOriginalEntryMaxBytes = attachmentOriginalCacheBytes ~/ 2;

final avatarCacheProvider = Provider<ByteCache>((ref) => NoopByteCache());
final attachmentOriginalCacheProvider = Provider<ByteCache>(
  (ref) => NoopByteCache(),
);

/// Link preview metadata and thumbnails, so a restart does not refetch every card.
final linkPreviewCacheProvider = Provider<ByteCache>((ref) => NoopByteCache());

ByteCache createAvatarCache() => kIsWeb
    ? NoopByteCache()
    : DiskByteCache(
        dirName: 'avatars',
        ceilingBytes: avatarCacheBytes,
        extension: 'img',
        trimEveryWrites: 25,
      );

ByteCache createAttachmentOriginalCache() => kIsWeb
    ? NoopByteCache()
    : DiskByteCache(
        dirName: 'attachment-originals',
        ceilingBytes: attachmentOriginalCacheBytes,
        extension: 'bin',
        trimEveryWrites: 5,
      );

ByteCache createLinkPreviewCache() => kIsWeb
    ? NoopByteCache()
    : DiskByteCache(
        dirName: 'link-previews',
        ceilingBytes: linkPreviewCacheBytes,
        extension: 'bin',
        trimEveryWrites: 25,
      );

/// Namespaces a key under one server, like the preview cache does.
String serverScopedKey(Uri server, String key) =>
    '${attachmentPreviewScope(server)}-$key';

/// Forgets everything cached for [server], when its account goes away.
Future<void> clearMediaDiskCaches(
  Uri server, {
  required ByteCache avatars,
  required ByteCache originals,
  required ByteCache linkPreviews,
}) async {
  final prefix = serverScopedKey(server, '');
  await avatars.removeWithPrefix(prefix);
  await originals.removeWithPrefix(prefix);
  await linkPreviews.removeWithPrefix(prefix);
}

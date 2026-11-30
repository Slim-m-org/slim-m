// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the link preview providers keep on disk: each URL's unfurled preview
/// (or the fact that it had none) with the time it was fetched, and the
/// proxied thumbnails, under one server-scoped namespace.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/disk_byte_cache.dart';
import '../../../providers/media_disk_caches.dart';

/// A stored preview is served as is for this long, then shown while a
/// background fetch checks it.
const linkPreviewFreshFor = Duration(hours: 24);

/// A stored "no preview" is trusted briefly: the page may gain one, and a
/// failed fetch is never stored as this.
const linkPreviewMissFreshFor = Duration(minutes: 15);

/// Replaced in tests to age a stored entry.
final linkPreviewClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// The disk key of [url]'s stored preview on [server].
String linkPreviewDataKey(Uri server, String url) {
  final digest = Sha256().toSync().hashSync(utf8.encode(url)).bytes;
  final hex = digest.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return serverScopedKey(server, 'preview-$hex');
}

/// The disk key of the thumbnail behind [token] on [server].
String linkPreviewImageKey(Uri server, String token) =>
    serverScopedKey(server, 'image-$token');

/// One stored answer for a link: a preview, or null for "had none".
class StoredLinkPreview {
  const StoredLinkPreview(this.fetchedAt, this.preview);

  final DateTime fetchedAt;
  final LinkPreview? preview;

  bool isFresh(DateTime now) =>
      now.difference(fetchedAt) <
      (preview == null ? linkPreviewMissFreshFor : linkPreviewFreshFor);
}

Future<StoredLinkPreview?> readStoredLinkPreview(
  ByteCache cache,
  Uri server,
  String url,
) async {
  final bytes = await cache.read(linkPreviewDataKey(server, url));
  if (bytes == null) return null;
  try {
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final preview = json['preview'];
    return StoredLinkPreview(
      DateTime.fromMillisecondsSinceEpoch(json['fetched_at'] as int),
      preview == null
          ? null
          : LinkPreview.fromJson(preview as Map<String, dynamic>),
    );
  } on Object catch (error, stack) {
    AppLog.swallowed(
      LogTag.media,
      'A stored link preview was unreadable; fetching it again',
      error,
      stack,
    );
    return null;
  }
}

Future<void> writeStoredLinkPreview(
  ByteCache cache,
  Uri server,
  String url,
  LinkPreview? preview,
  DateTime fetchedAt,
) => cache.write(
  linkPreviewDataKey(server, url),
  Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'fetched_at': fetchedAt.millisecondsSinceEpoch,
        'preview': preview?.toJson(),
      }),
    ),
  ),
);

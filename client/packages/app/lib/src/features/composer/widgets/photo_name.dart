// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The name a picked library photo is attached under.
library;

// A content hash, or the bare media id the Android photo picker hands out.
final _generated = RegExp(r'^([0-9a-f]{16,}|\d{6,})$', caseSensitive: false);

/// [title] when the library gave a readable one, else "Photo 2026-12-01 21.14"
/// from when it was taken. The extension is always [cacheName]'s, because the
/// library's title can still say HEIC for a file exported as JPEG.
///
/// The cached copy is named by a content hash, which says nothing to the person
/// reading the tile.
String readablePhotoName({
  required String? title,
  required String cacheName,
  required DateTime taken,
  bool isVideo = false,
}) {
  final dot = cacheName.lastIndexOf('.');
  final extension = dot > 0 ? cacheName.substring(dot) : '';
  final given = title?.trim();
  if (given != null && given.isNotEmpty && !_generated.hasMatch(_stem(given))) {
    return '${_stem(given)}$extension';
  }
  String two(int v) => v.toString().padLeft(2, '0');
  final stamp =
      '${taken.year}-${two(taken.month)}-${two(taken.day)} '
      '${two(taken.hour)}.${two(taken.minute)}';
  return '${isVideo ? 'Video' : 'Photo'} $stamp$extension';
}

String _stem(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

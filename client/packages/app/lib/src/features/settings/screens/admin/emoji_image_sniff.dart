// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the server would say about an image's own bytes, read from its header
/// at review time so a wrong type or an oversized image never waits for Create.
library;

/// The server's per-side limit on an emoji, in pixels.
const int maxEmojiSide = 1024;

const notAnImageProblem = 'Not a PNG, JPEG, GIF or WEBP image.';
const tooManyPixelsProblem = 'Larger than 1024 pixels on a side.';

/// The problem with [bytes] as an emoji image, or null when the header looks fine.
String? sniffEmojiImageProblem(List<int> bytes) {
  final size = _headerSize(bytes);
  if (size == null) return _isKnownType(bytes) ? null : notAnImageProblem;
  return size.$1 > maxEmojiSide || size.$2 > maxEmojiSide
      ? tooManyPixelsProblem
      : null;
}

bool _startsWith(List<int> b, List<int> prefix, [int at = 0]) {
  if (b.length < at + prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (b[at + i] != prefix[i]) return false;
  }
  return true;
}

const _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
const _gif = [0x47, 0x49, 0x46, 0x38];
const _riff = [0x52, 0x49, 0x46, 0x46];
const _webp = [0x57, 0x45, 0x42, 0x50];
const _jpeg = [0xFF, 0xD8, 0xFF];

bool _isWebp(List<int> b) => _startsWith(b, _riff) && _startsWith(b, _webp, 8);

bool _isKnownType(List<int> b) =>
    _startsWith(b, _png) ||
    _startsWith(b, _gif) ||
    _startsWith(b, _jpeg) ||
    _isWebp(b);

int _le16(List<int> b, int at) => b[at] | b[at + 1] << 8;
int _be16(List<int> b, int at) => b[at] << 8 | b[at + 1];
int _be32(List<int> b, int at) => _be16(b, at) << 16 | _be16(b, at + 2);

/// Width and height from the header, or null when the type or header is not readable.
(int, int)? _headerSize(List<int> b) {
  if (_startsWith(b, _png)) {
    return b.length >= 24 ? (_be32(b, 16), _be32(b, 20)) : null;
  }
  if (_startsWith(b, _gif)) {
    return b.length >= 10 ? (_le16(b, 6), _le16(b, 8)) : null;
  }
  if (_startsWith(b, _jpeg)) return _jpegSize(b);
  if (_isWebp(b)) return _webpSize(b);
  return null;
}

(int, int)? _jpegSize(List<int> b) {
  var at = 2;
  while (at + 9 < b.length) {
    if (b[at] != 0xFF) return null;
    final marker = b[at + 1];
    final isFrame =
        marker >= 0xC0 &&
        marker <= 0xCF &&
        marker != 0xC4 &&
        marker != 0xC8 &&
        marker != 0xCC;
    if (isFrame) return (_be16(b, at + 7), _be16(b, at + 5));
    at += 2 + _be16(b, at + 2);
  }
  return null;
}

(int, int)? _webpSize(List<int> b) {
  if (b.length < 30) return null;
  final kind = String.fromCharCodes(b.sublist(12, 16));
  switch (kind) {
    case 'VP8 ':
      return (_le16(b, 26) & 0x3FFF, _le16(b, 28) & 0x3FFF);
    case 'VP8L':
      final bits = b[21] | b[22] << 8 | b[23] << 16 | b[24] << 24;
      return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
    case 'VP8X':
      final w = b[24] | b[25] << 8 | b[26] << 16;
      final h = b[27] | b[28] << 8 | b[29] << 16;
      return (w + 1, h + 1);
  }
  return null;
}

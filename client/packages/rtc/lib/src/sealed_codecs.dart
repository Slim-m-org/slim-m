// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which video codecs an encrypted call may use.
library;

import 'readable_failure.dart';

/// The codecs whose frames are encrypted whole, but for the few header bytes a media server needs.
const _sealedCodecs = {'vp8', 'h264'};

bool isSealedCodec(String name) =>
    _sealedCodecs.contains(name.toLowerCase().replaceFirst('video/', ''));

/// Throws when a track would use a codec that is not encrypted whole, whoever asked for it.
void refuseOpenCodecs(Iterable<String> codecs) {
  for (final codec in codecs) {
    final name = codec.toLowerCase();
    if (name.isEmpty || name.startsWith('audio/')) continue;
    if (!isSealedCodec(name)) throw UnsealableCodec(name);
  }
}

class UnsealableCodec implements Exception, ReadableFailure {
  const UnsealableCodec(this.codec);

  final String codec;

  @override
  String toString() => 'An encrypted call cannot send $codec.';
}

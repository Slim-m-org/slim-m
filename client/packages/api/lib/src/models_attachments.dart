// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Attachments: uploaded once, referenced by content hash on a message, and
/// the raw bytes a fetch (of either an attachment or an avatar) returns.
///
/// Split out of models.dart purely to stay under this repo's line budget; see
/// that file for how the pieces are recombined into one import.
library;

import 'dart:typed_data';

/// An attachment's metadata, as it rides along on a message or as returned
/// fresh from an upload.
class Attachment {
  const Attachment({
    required this.id,
    required this.filename,
    required this.contentType,
    required this.size,
    this.spoiler = false,
    this.original,
    this.voice,
    this.transcript,
    this.width,
    this.height,
    this.gif,
  });

  /// Hex sha256 of the stored bytes. Also the path segment a fetch uses, and
  /// content-addressed, so the same id can legitimately ride on more than
  /// one message.
  final String id;

  /// Sanitized display name, as the message's sender uploaded the bytes, else
  /// the first upload's; a forward keeps its original's.
  final String filename;

  /// One of a fixed server-side allowlist, decided by sniffing the uploaded
  /// bytes, never a client-declared header or filename extension.
  final String contentType;
  final int size;

  /// [filename] with the ending of the file that is stored, which another one
  /// took the place of when the server made it smaller.
  String get savedName {
    final endings = switch (contentType) {
      'image/jpeg' => const ['jpg', 'jpeg', 'jpe', 'jfif'],
      'image/png' => const ['png'],
      'video/mp4' => const ['mp4', 'm4v', 'mov'],
      _ => const <String>[],
    };
    final dot = filename.lastIndexOf('.');
    final ending = filename.substring(dot + 1).toLowerCase();
    final isOther =
        const {'png', 'bmp', 'tif', 'tiff', 'webp', 'webm'}.contains(ending);
    return dot < 1 || endings.isEmpty || endings.contains(ending) || !isOther
        ? filename
        : '${filename.substring(0, dot)}.${endings.first}';
  }

  /// Shown behind a spoiler on the message carrying it; per message, never
  /// a property of the bytes, and a forward of a hidden file stays hidden.
  final bool spoiler;

  /// The file as uploaded, kept beside this compressed copy when the space
  /// keeps originals; fetched with `fetchAttachment`'s original flag.
  final AttachmentOriginal? original;

  /// Set when this is a voice message recorded in the composer.
  final VoiceInfo? voice;

  /// What was heard, while the Space transcribes voice messages.
  final VoiceTranscript? transcript;

  /// The size in pixels a video or [gif] is shown at, both or neither; null
  /// for any other file and where the server does not know it.
  final int? width;
  final int? height;

  /// Set when this is the gif of a link in the message.
  final AttachmentGif? gif;

  /// This attachment with [transcript] in place of the one it carried.
  Attachment withTranscript(VoiceTranscript? transcript) => Attachment(
        id: id,
        filename: filename,
        contentType: contentType,
        size: size,
        spoiler: spoiler,
        original: original,
        voice: voice,
        transcript: transcript,
        width: width,
        height: height,
        gif: gif,
      );

  /// This attachment behind a spoiler, which a bot's layout can ask for.
  Attachment get asSpoiler => Attachment(
        id: id,
        filename: filename,
        contentType: contentType,
        size: size,
        spoiler: true,
        original: original,
        voice: voice,
        transcript: transcript,
        width: width,
        height: height,
        gif: gif,
      );

  /// This attachment as the file that was uploaded, for saving it.
  Attachment? get asOriginal {
    final kept = original;
    if (kept == null) return null;
    return Attachment(
      id: id,
      filename: kept.filename,
      contentType: contentType,
      size: kept.size,
    );
  }

  factory Attachment.fromJson(Map<String, dynamic> json) {
    final pixels = _pixelsOf(json);
    return Attachment(
      id: json['id'] as String,
      filename: json['filename'] as String,
      contentType: json['content_type'] as String,
      size: json['size'] as int,
      spoiler: json['spoiler'] as bool? ?? false,
      original: json['original'] == null
          ? null
          : AttachmentOriginal.fromJson(
              json['original'] as Map<String, dynamic>,
            ),
      voice: json['voice'] == true ? VoiceInfo.fromJson(json) : null,
      transcript: json['transcript'] == null
          ? null
          : VoiceTranscript.fromJson(
              json['transcript'] as Map<String, dynamic>,
            ),
      width: pixels?.width,
      height: pixels?.height,
      gif: json['gif'] == null
          ? null
          : AttachmentGif.fromJson(json['gif'] as Map<String, dynamic>),
    );
  }

  /// Half a size, or a side of zero, is as good as none.
  static ({int width, int height})? _pixelsOf(Map<String, dynamic> json) =>
      switch ((json['width'], json['height'])) {
        (final int width, final int height) when width > 0 && height > 0 => (
            width: width,
            height: height
          ),
        _ => null,
      };
}

/// What a file that stands for a link to a gif has beside the rest. The file
/// is a short silent video, or a moving picture.
class AttachmentGif {
  const AttachmentGif({required this.link});

  /// The address in the message's text that the gif is shown for.
  final String link;

  factory AttachmentGif.fromJson(Map<String, dynamic> json) =>
      AttachmentGif(link: json['link'] as String);
}

/// What a voice message's player needs: its length and 64 loudness buckets.
class VoiceInfo {
  const VoiceInfo({required this.duration, required this.waveform});

  /// How many loudness buckets a waveform has.
  static const buckets = 64;

  final Duration duration;

  /// [buckets] values from 0 to 255.
  final List<int> waveform;

  /// Reads the `duration_ms` and `waveform` of an attachment object.
  factory VoiceInfo.fromJson(Map<String, dynamic> json) => VoiceInfo(
        duration: Duration(milliseconds: json['duration_ms'] as int? ?? 0),
        waveform: (json['waveform'] as List<dynamic>? ?? const [])
            .map((v) => v as int)
            .toList(growable: false),
      );
}

enum VoiceTranscriptStatus {
  pending,
  ready,
  failed;

  static VoiceTranscriptStatus parse(String? raw) => switch (raw) {
        'ready' => ready,
        'failed' => failed,
        _ => pending,
      };
}

/// The text of a voice message.
class VoiceTranscript {
  const VoiceTranscript({required this.status, this.text = ''});

  final VoiceTranscriptStatus status;

  /// Empty until [status] is ready, and when nothing was said.
  final String text;

  /// Reads the `status` and `text` of a transcript object or a live frame.
  factory VoiceTranscript.fromJson(Map<String, dynamic> json) =>
      VoiceTranscript(
        status: VoiceTranscriptStatus.parse(json['status'] as String?),
        text: json['text'] as String? ?? '',
      );
}

/// The uploaded file kept beside a compressed attachment.
class AttachmentOriginal {
  const AttachmentOriginal({required this.size, required this.filename});

  final int size;

  /// The name it was uploaded under.
  final String filename;

  factory AttachmentOriginal.fromJson(Map<String, dynamic> json) =>
      AttachmentOriginal(
        size: json['size'] as int,
        filename: json['filename'] as String,
      );
}

/// Raw bytes fetched from an octet-stream endpoint (an attachment or an
/// avatar), plus the content type the server declared for them.
///
/// Neither fetch's response body is JSON, so this is a client-side wrapper
/// around the transport reply rather than a modelled wire schema.
class FetchedBytes {
  const FetchedBytes({required this.bytes, required this.contentType});

  final Uint8List bytes;
  final String contentType;
}

/// An attachment response whose body has not been read yet, for a caller that
/// writes it to disk as it arrives instead of holding it in memory.
///
/// Cancelling the subscription to [body] closes the connection, which is how
/// a download is stopped on the wire.
class AttachmentDownload {
  const AttachmentDownload({
    required this.body,
    required this.contentType,
    this.contentLength,
    this.statusCode = 200,
    this.contentRange,
    this.acceptRanges,
  });

  final Stream<List<int>> body;
  final String contentType;

  /// Null when the server did not say, in which case progress has no total.
  final int? contentLength;

  /// 206 when the server answered the byte range that was asked for.
  final int statusCode;

  /// The `Content-Range` of a 206, null otherwise.
  final String? contentRange;

  /// The `Accept-Ranges` the server sent, null when it said nothing.
  final String? acceptRanges;
}

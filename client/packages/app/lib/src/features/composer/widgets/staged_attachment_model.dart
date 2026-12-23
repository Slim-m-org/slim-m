// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The staged-attachment model: bodies, sources and the sealed staged states.
library;

import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart' show DropItem;
import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../widgets/transfer_meter.dart';

/// What an upload reads from: held bytes for a small pick, or a re-openable
/// stream for a file too big to hold, so a 5 GB pick never lands in memory.
///
/// [open] is a factory because a retry, or the refresh after a 401, reads the
/// body again from the start.
class AttachmentBody {
  AttachmentBody.memory(Uint8List this.bytes)
    : length = bytes.length,
      open = (() => Stream.value(bytes)),
      openAt = null;

  AttachmentBody.stream({required this.length, required this.open, this.openAt})
    : bytes = null;

  final int length;

  /// Null for a streamed body, which has no preview to draw.
  final Uint8List? bytes;
  final Stream<List<int>> Function() open;

  /// Reads from a byte offset, where the source can seek; otherwise a resumed
  /// upload re-reads [open] up to the offset.
  final Stream<List<int>> Function(int offset)? openAt;

  /// Stops a resumable upload of this body when its tile goes away.
  final api.UploadCancelToken cancel = api.UploadCancelToken();

  api.UploadSource get source => api.UploadSource(open: open, openAt: openAt);
}

/// A picked or dropped file, read only when it is staged: its size is known
/// up front, and its content is read whole or streamed depending on that size.
class FileSource {
  const FileSource({
    required this.name,
    required this.length,
    required this.readAll,
    required this.openRead,
    this.openReadAt,
  });

  final String name;
  final Future<int> Function() length;
  final Future<Uint8List> Function() readAll;
  final Stream<List<int>> Function() openRead;
  final Stream<List<int>> Function(int offset)? openReadAt;
}

/// [file] as the staging path reads it: by name, by length and in slices.
FileSource dropFileSource(DropItem file) => FileSource(
  name: file.name,
  length: file.length,
  readAll: file.readAsBytes,
  openRead: file.openRead,
  openReadAt: (offset) => file.openRead(offset),
);

/// Files up to this size are read whole, which also gives them a preview;
/// anything larger is streamed from disk so it never sits in memory.
const kInMemoryAttachmentBytes = 8 * 1024 * 1024;

/// One attachment as the composer sees it, from the moment it is picked.
/// [body] and [filename] never change once staged; a retry restages the same
/// body rather than asking wherever it came from for a fresh read, since a
/// picker or a clipboard cannot be replayed on demand.
sealed class StagedAttachment {
  const StagedAttachment({
    required this.localId,
    required this.filename,
    required this.body,
  });

  /// A client-only id: nothing here is uploaded yet when one is minted, so
  /// it cannot be the server's own content hash.
  final String localId;
  final String filename;
  final AttachmentBody body;

  Uint8List? get bytes => body.bytes;
}

/// What an upload has moved so far, which is what changes on every chunk:
/// [sent] the server holds, [sending] the network has taken, never less.
/// [queued] while the file waits for other uploads to free a slot.
typedef UploadProgress = ({
  int sent,
  int sending,
  bool reconnecting,
  bool queued,
});

/// Picked, and the upload has not yet resolved either way. [sent] is how many
/// of the body's bytes the server holds; for a file sent as one request, which
/// has no acknowledgement before its answer, how many the network has taken.
///
/// Progress lives in [progress] rather than in a replaced instance, so a
/// chunk repaints the one tile that draws it and not everything listening to
/// the staging.
class UploadingAttachment extends StagedAttachment {
  UploadingAttachment({
    required super.localId,
    required super.filename,
    required super.body,
    int sent = 0,
    this.meter,
    bool reconnecting = false,
    bool queued = false,
  }) : _progress = ValueNotifier((
         sent: sent,
         sending: sent,
         reconnecting: reconnecting,
         queued: queued,
       ));

  final ValueNotifier<UploadProgress> _progress;

  ValueListenable<UploadProgress> get progress => _progress;

  int get sent => _progress.value.sent;

  /// The connection dropped and the upload is retrying from where it got to.
  bool get reconnecting => _progress.value.reconnecting;

  /// Speed and time left; null where nothing measures it.
  final TransferMeter? meter;

  /// 0 to 1, for a progress bar.
  double get fraction => fractionOf(sent);

  double fractionOf(int sent) =>
      body.length == 0 ? 0 : (sent / body.length).clamp(0.0, 1.0);

  /// Every byte is handed to the network and the server has not answered.
  /// A socket buffers far ahead of a slow link, so how much has arrived is
  /// unknown here and no percentage would be honest.
  bool awaitingServer(UploadProgress progress) =>
      !progress.reconnecting &&
      !progress.queued &&
      progress.sent >= body.length;

  bool _released = false;

  /// A no-op once [release]d: a cancelled upload can still report a last chunk.
  /// The [meter] follows what the network takes, the link's own rate, so it
  /// keeps moving while a part waits for the server's acknowledgement.
  void report({int? sent, int? sending, bool? reconnecting, bool? queued}) {
    if (_released) return;
    final now = _progress.value;
    final held = sent ?? now.sent;
    final taken = sending ?? math.max(now.sending, held);
    _progress.value = (
      sent: held,
      sending: taken,
      reconnecting: reconnecting ?? now.reconnecting,
      queued: queued ?? now.queued,
    );
    if (sent != null || sending != null) meter?.record(taken);
  }

  /// Ends [progress]; the tile showing it detaches on its own.
  void release() {
    _released = true;
    _progress.dispose();
  }
}

/// What an upload reports back while it runs. Callable as the progress
/// callback itself; [resumeKey] names this staged file across retries, so a
/// retry carries on from where a failed upload stopped.
class UploadReport {
  const UploadReport({
    required this.resumeKey,
    required void Function(int sent) onProgress,
    required this.onRetrying,
    void Function(int sending)? onSending,
    void Function(bool queued)? onQueued,
  }) : _onProgress = onProgress,
       _onSending = onSending,
       _onQueued = onQueued;

  /// Reports into [item]'s own progress, which only its tile draws.
  factory UploadReport.into(
    UploadingAttachment item, {
    required String resumeKey,
  }) => UploadReport(
    resumeKey: resumeKey,
    onProgress: (sent) => item.report(sent: sent),
    onSending: (sending) => item.report(sending: sending),
    onQueued: (queued) => item.report(queued: queued),
    onRetrying: (retrying) {
      // The old link's speed says nothing about the one after a reconnect.
      if (retrying) item.meter?.reset();
      item.report(reconnecting: retrying);
    },
  );

  final String resumeKey;
  final void Function(int sent) _onProgress;
  final void Function(int sending)? _onSending;
  final void Function(bool queued)? _onQueued;
  final void Function(bool retrying) onRetrying;

  void call(int sent) => _onProgress(sent);

  void onSending(int sending) => _onSending?.call(sending);

  void onQueued(bool queued) => _onQueued?.call(queued);
}

/// Uploaded: [attachment] is what a send may reference.
class UploadedAttachment extends StagedAttachment {
  const UploadedAttachment({
    required super.localId,
    required super.filename,
    required super.body,
    required this.attachment,
  });

  final api.Attachment attachment;
}

/// The upload failed. [message] is already a plain sentence from
/// [describeApiFailure], never the raw exception.
class FailedAttachment extends StagedAttachment {
  const FailedAttachment({
    required super.localId,
    required super.filename,
    required super.body,
    required this.message,
  });

  final String message;
}

/// The video file types a message accepts, without the dot.
const videoFileExtensions = ['mp4', 'webm', 'mov', 'mkv', 'm4v'];

/// [looksLikeImage]'s twin for video, for offering a spoiler before upload.
bool looksLikeVideo(String filename) {
  final dot = filename.lastIndexOf('.');
  if (dot < 0) return false;
  return videoFileExtensions.contains(
    filename.substring(dot + 1).toLowerCase(),
  );
}

/// A small, deliberately client-only guess at whether [filename] is worth a
/// thumbnail.
///
/// The server sniffs the real content type after upload (see `media.rs`);
/// this only decides what is worth *trying* to draw before that answer
/// exists, and `StagedAttachmentTile`'s `errorBuilder` is what a wrong guess
/// falls back to.
bool looksLikeImage(String filename) {
  final dot = filename.lastIndexOf('.');
  if (dot == -1) return false;
  const imageExtensions = {'.png', '.jpg', '.jpeg', '.gif', '.webp'};
  return imageExtensions.contains(filename.substring(dot).toLowerCase());
}

/// What a send takes from the staging: the uploaded ids in display order,
/// and which of them go behind a spoiler.
class StagedSend {
  const StagedSend(
    this.ids, {
    this.spoilerIds = const [],
    this.attachments = const [],
  }) : dropped = false;

  /// What a queued send gets once every file it waited for was removed: nothing to send.
  const StagedSend.dropped()
    : ids = const [],
      spoilerIds = const [],
      attachments = const [],
      dropped = true;

  /// True when the files are gone, so the text goes back to the composer unsent.
  final bool dropped;

  final List<String> ids;

  /// The uploaded files behind [ids], kept so Edit can rebuild their chips.
  final List<api.Attachment> attachments;
  final List<String> spoilerIds;
}

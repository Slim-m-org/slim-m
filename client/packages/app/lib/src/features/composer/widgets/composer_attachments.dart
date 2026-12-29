// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picked attachment from the moment it appears in the composer, through
/// its upload, to whichever of ready or failed resolves.
///
/// Split out of `composer.dart`, already near its line budget: a picked file
/// has to be visible the instant it is picked, never only once its upload
/// succeeds, which needs a real model for "still uploading" and "failed,
/// retryable" rather than the plain `Attachment` list plus an `uploading`
/// bool a first version of this file held. `staged_attachment_tile.dart` is
/// the widget this model renders into, split out on its own for the same
/// line-budget reason.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../widgets/transfer_meter.dart';
import '../../../format.dart';
import 'attachment_limit.dart';
import 'picker_temp_files.dart';
import 'staged_attachment_model.dart';
import 'unload_guard.dart';

export 'attachment_staging_provider.dart';
export 'staged_attachment_model.dart';

/// The files one message carries; the server refuses a send with more.
const kMaxStagedAttachments = api.InputLimits.attachmentsPerMessage;

/// Stages attachments for one channel's composer: a pick is visible the
/// moment it happens, its upload runs in the background, and a failure stays
/// in place until it is retried or removed rather than vanishing.
///
/// One per channel, held by [attachmentStagingProvider] for the session, so
/// what was picked in a channel is still there when that channel is reopened
/// and never rides into another one. A [ChangeNotifier] like the composer's
/// own `TextEditingController`, since the composer is its only reader.
class AttachmentStagingController extends ChangeNotifier {
  AttachmentStagingController({
    required this.upload,
    this.onFailure,
    this.onAbandon,
    this.maxBytes,
    this.tempFiles,
    this.holdKeepAlive,
    this.limit = kMaxStagedAttachments,
    this.holder = 'one message holds',
    this.swapsFor,
    this.held,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Holds the process alive while a queued send waits and runs; returns its release.
  final void Function() Function()? holdKeepAlive;
  void Function()? _releaseKeepAlive;

  /// How many files are taken, and by what, as a refusal names it.
  final int limit;
  final String holder;

  /// Why nothing may be added at all just now, or null.
  final String? Function()? held;

  /// Shows [held]'s sentence, and answers whether there was one.
  bool refuseIfHeld() {
    final message = held?.call();
    if (message != null) refuse(message);
    return message != null;
  }

  /// Set where a new file takes the place of the one before, which stays until
  /// the new one is stored and this says it will do.
  final bool Function(api.Attachment file)? swapsFor;

  /// The stored file a new one would take the place of.
  UploadedAttachment? get _standing => _items
      .whereType<UploadedAttachment>()
      .where((a) => swapsFor!(a.attachment))
      .firstOrNull;

  /// Clears what a new file replaces at once: anything but [_standing].
  void _makeRoom() {
    if (swapsFor == null) return;
    final standing = _standing;
    for (final a in [..._items]) {
      if (a != standing) remove(a.localId);
    }
  }

  void _swapIn(String localId, api.Attachment stored) {
    if (!(swapsFor?.call(stored) ?? false)) return;
    for (final a in [..._items]) {
      if (a.localId != localId) remove(a.localId);
    }
  }

  void _releaseHold() {
    final release = _releaseKeepAlive;
    _releaseKeepAlive = null;
    release?.call();
  }

  /// Told the resume key of a failed upload that was removed, not retried.
  final void Function(String resumeKey)? onAbandon;

  /// Told when this list stops reading picked files, so their copies can go.
  final PickerTempFiles? tempFiles;

  int _staging = 0;

  /// An upload or a retry still reads its file, and so does a pick being staged.
  void _syncReading() => tempFiles?.update(
    this,
    reading: _staging > 0 || _items.any((a) => a is! UploadedAttachment),
  );

  String _resumeKey(String localId) => '$_instance/$localId';

  final DateTime Function() _clock;

  /// Keeps resume keys from two controllers' `staged-1` apart.
  final int _instance = _nextInstance++;
  static int _nextInstance = 0;

  /// The caller's per-file limit, or null when it is unknown, in which case
  /// the server is left to refuse an oversize upload itself.
  final Future<AttachmentLimit?> Function()? maxBytes;

  /// Uploads [body], reporting bytes sent through the callback, and answers
  /// the stored attachment, or throws [api.ApiException] on failure.
  final Future<api.Attachment> Function(
    AttachmentBody body,
    String filename,
    UploadReport report,
  )
  upload;

  /// Told of every failed upload with the raw error, for the debug log.
  final void Function(String filename, Object error)? onFailure;

  final List<StagedAttachment> _items = [];
  List<StagedAttachment> get items => List.unmodifiable(_items);

  bool get isEmpty => _items.isEmpty;

  /// Whether a send has to wait: something here has not resolved to a real
  /// attachment id yet, either because it is still uploading or because it
  /// failed and needs a retry or a removal before it stops claiming a slot.
  bool get hasBlockingAttachment => _items.any((a) => a is! UploadedAttachment);

  int get uploadingCount => _items.whereType<UploadingAttachment>().length;

  Future<void> Function(StagedSend staged)? _queuedSend;

  /// The files that were staged when Send was pressed; later ones belong to the next message.
  Set<String> _queuedFiles = const {};

  /// Whether a send was pressed while uploads ran and waits for them.
  bool get hasQueuedSend => _queuedSend != null;

  /// Sends through [send] once nothing staged is uploading or failed, with the
  /// files that uploaded; the closure carries its own text, so it outlives the composer.
  void queueSend(Future<void> Function(StagedSend staged) send) {
    _queuedSend = send;
    _queuedFiles = {for (final a in _items) a.localId};
    _releaseKeepAlive ??= holdKeepAlive?.call();
    notifyListeners();
  }

  void _flushQueuedSend() {
    final send = _queuedSend;
    if (send == null) return;
    final waitedFor = _items
        .where((a) => _queuedFiles.contains(a.localId))
        .toList();
    if (waitedFor.any((a) => a is! UploadedAttachment)) {
      // Only a retry or a removal moves it on, so nothing needs the process kept alive.
      if (uploadingCount == 0) _releaseHold();
      return;
    }
    _queuedSend = null;
    final files = _queuedFiles;
    _queuedFiles = const {};
    final done = waitedFor.isEmpty
        ? send(const StagedSend.dropped())
        : sendReady(send, only: files);
    unawaited(done.whenComplete(_releaseHold));
  }

  int get failedCount => _items.whereType<FailedAttachment>().length;

  /// Whether another file would be one more than is taken.
  bool get isFull => _items.length >= limit;

  /// The sentence a refused [filename] gets once [isFull].
  String _fullRefusal(String filename) => refuse(
    '$filename was not added: $holder up to '
    '$limit ${limit == 1 ? 'file' : 'files'}.',
  );

  bool _isStaged(String attachmentId) => _items
      .whereType<UploadedAttachment>()
      .any((a) => a.attachment.id == attachmentId);

  String _duplicateRefusal(String filename) =>
      refuse('$filename is already attached.');

  String? _refusal;

  /// Why the latest file offered here was not taken, shown until dismissed,
  /// sent past or cleared by the next pick: a refused file never appears in
  /// the tray, so this sentence is the only trace of it.
  String? get refusal => _refusal;

  void dismissRefusal() {
    if (_refusal == null) return;
    _refusal = null;
    notifyListeners();
  }

  /// Says [message] about a file that was not taken.
  String refuse(String message) {
    _refusal = message;
    notifyListeners();
    return message;
  }

  /// The ids a send may reference. Deliberately only the uploaded ones: a
  /// caller must also check [hasBlockingAttachment] first, or a send while
  /// something is still pending would go out short of what was staged.
  List<String> get readyIds => _items
      .whereType<UploadedAttachment>()
      .map((a) => a.attachment.id)
      .toList(growable: false);

  int _nextLocalId = 0;

  final Set<String> _spoilers = {};

  /// Whether the staged item [localId] will be sent behind a spoiler.
  bool isSpoiler(String localId) => _spoilers.contains(localId);

  void toggleSpoiler(String localId) {
    if (!_spoilers.remove(localId)) _spoilers.add(localId);
    notifyListeners();
  }

  /// Stages [attachment] as already uploaded, with [bytes] purely for the
  /// tile's own local preview - the picker (`gif_picker.dart`'s own selectGif
  /// call) already stored it server-side, so there is no upload to run here,
  /// unlike [stage]. Answers the refusal sentence once [isFull], else null.
  String? addResolved(api.Attachment attachment, Uint8List bytes) {
    if (isFull) return _fullRefusal(attachment.filename);
    if (_isStaged(attachment.id)) return _duplicateRefusal(attachment.filename);
    final localId = 'staged-${_nextLocalId++}';
    _items.add(
      UploadedAttachment(
        localId: localId,
        filename: attachment.filename,
        body: AttachmentBody.memory(bytes),
        attachment: attachment,
      ),
    );
    notifyListeners();
    return null;
  }

  /// Puts back the files of a failed send the person chose to edit: already
  /// uploaded, so there are no bytes for a preview, and their spoiler marks stay.
  void restore(List<api.Attachment> attachments) {
    for (final attachment in attachments) {
      if (addResolved(attachment, Uint8List(0)) != null) continue;
      if (attachment.spoiler) _spoilers.add(_items.last.localId);
    }
    notifyListeners();
  }

  /// Stages [bytes] and returns once it is in [items], before the upload
  /// this starts has any chance to resolve - a caller awaiting this sees the
  /// pending entry, never a gap where nothing is staged at all. Answers the
  /// refusal sentence once [isFull], else null.
  Future<String?> stage(Uint8List bytes, String filename) {
    Future<String?> enter([String? tooBig]) async =>
        tooBig ?? await stageBody(AttachmentBody.memory(bytes), filename);
    // With no limit to ask for, the tile is in [items] before this returns.
    return maxBytes == null
        ? enter()
        : _refuseOversize(filename, bytes.length).then(enter);
  }

  /// Stages [file], first refusing it when it is over the caller's limit, and
  /// naming it when it cannot be read.
  ///
  /// The tile is shown before the content is read, so a large pick appears at
  /// once. Answers the refusal sentence, or null when it was staged.
  Future<String?> stageFile(FileSource file) async {
    if (_closed) return null;
    if (refuseIfHeld()) return refusal;
    if (isFull && swapsFor == null) {
      _syncReading();
      return _fullRefusal(file.name);
    }
    _staging += 1;
    _syncReading();
    try {
      return await _stageChecked(file);
    } on Object catch (error, stack) {
      api.reportFailure(
        api.LogTag.media,
        'read a file to attach',
        error,
        stack,
      );
      return refuse('Could not read ${file.name}.');
    } finally {
      _staging -= 1;
      _syncReading();
    }
  }

  Future<String?> _stageChecked(FileSource file) async {
    final length = await file.length();
    final tooBig = await _refuseOversize(file.name, length);
    if (tooBig != null) return tooBig;
    if (length <= kInMemoryAttachmentBytes) {
      final bytes = await file.readAll();
      return stageBody(AttachmentBody.memory(bytes), file.name);
    }
    return stageBody(
      AttachmentBody.stream(
        length: length,
        open: file.openRead,
        openAt: file.openReadAt,
      ),
      file.name,
    );
  }

  Future<String?> _refuseOversize(String name, int length) async {
    final limit = await maxBytes?.call();
    final sentence = oversizeRefusal(name, length, limit);
    if (sentence == null) return null;
    onFailure?.call(
      name,
      'a file of ${formatByteSize(length)} is over the limit of '
      '${formatByteSize(limit!.bytes)}',
    );
    return refuse(sentence);
  }

  /// [stage] for any [AttachmentBody], including a streamed one.
  Future<String?> stageBody(AttachmentBody body, String filename) async {
    if (_closed) return null;
    if (refuseIfHeld()) return refusal;
    _makeRoom();
    if (isFull && swapsFor == null) return _fullRefusal(filename);
    final item = _uploading('staged-${_nextLocalId++}', filename, body);
    _items.add(item);
    notifyListeners();
    unawaited(_runUpload(item));
    return null;
  }

  UploadingAttachment _uploading(
    String localId,
    String filename,
    AttachmentBody body,
  ) => UploadingAttachment(
    localId: localId,
    filename: filename,
    body: body,
    meter: TransferMeter(_clock),
  );

  /// Restages a failed upload's own bytes, rather than asking the caller
  /// for a fresh pick: a browser or file-system picker cannot be replayed
  /// on its own initiative.
  void retry(String localId) {
    final index = _items.indexWhere((a) => a.localId == localId);
    final current = index == -1 ? null : _items[index];
    if (current is! FailedAttachment) return;
    final item = _uploading(localId, current.filename, current.body);
    _items[index] = item;
    if (_queuedSend != null) _releaseKeepAlive ??= holdKeepAlive?.call();
    notifyListeners();
    unawaited(_runUpload(item));
  }

  /// Hands the uploaded ids to [send], taking them out of the staging in the
  /// same synchronous step so a second send finds nothing left to post. They
  /// go back if [send] throws before the message was queued.
  Future<void> sendReady(
    Future<void> Function(StagedSend staged) send, {
    Set<String>? only,
  }) async {
    bool wanted(StagedAttachment a) =>
        a is UploadedAttachment && (only == null || only.contains(a.localId));
    final taken = _items.whereType<UploadedAttachment>().where(wanted).toList();
    if (taken.isNotEmpty) {
      _items.removeWhere(wanted);
      notifyListeners();
    }
    try {
      await send(
        StagedSend(
          [for (final a in taken) a.attachment.id],
          attachments: [for (final a in taken) a.attachment],
          spoilerIds: [
            for (final a in taken)
              if (_spoilers.contains(a.localId)) a.attachment.id,
          ],
        ),
      );
      _spoilers.removeAll([for (final a in taken) a.localId]);
      _syncReading();
      dismissRefusal();
    } on Object {
      _items.insertAll(0, taken);
      notifyListeners();
      rethrow;
    }
  }

  void remove(String localId) {
    for (final a in _items.where((a) => a.localId == localId)) {
      _drop(a);
    }
    _items.removeWhere((a) => a.localId == localId);
    _spoilers.remove(localId);
    _syncReading();
    notifyListeners();
  }

  /// Drops every failed file at once, so a burst refused by the rate limit
  /// is one tap to clear rather than one per tile.
  void removeFailed() {
    final failed = _items.whereType<FailedAttachment>().toList();
    if (failed.isEmpty) return;
    failed.forEach(_drop);
    _items.removeWhere((a) => a is FailedAttachment);
    _spoilers.removeAll([for (final a in failed) a.localId]);
    _syncReading();
    notifyListeners();
  }

  void _stopIfUploading(StagedAttachment a) {
    if (a is! UploadingAttachment) return;
    a.body.cancel.cancel();
    a.release();
  }

  /// For an explicit remove, never teardown: a failed file's kept session goes.
  void _drop(StagedAttachment a) {
    _stopIfUploading(a);
    // A retry still waiting for a slot has not taken its kept session yet.
    if (a is FailedAttachment || a is UploadingAttachment) {
      onAbandon?.call(_resumeKey(a.localId));
    }
  }

  @override
  void notifyListeners() {
    guardUnload(this, active: _items.isNotEmpty);
    super.notifyListeners();
    if (_queuedSend != null) scheduleMicrotask(_flushQueuedSend);
  }

  /// Set once the account or thread this belonged to is gone, so a pick that lands late stages nothing.
  bool _closed = false;

  @override
  void dispose() {
    _closed = true;
    _queuedSend = null;
    _releaseHold();
    _items.forEach(_stopIfUploading);
    guardUnload(this, active: false);
    _items.clear();
    _syncReading();
    super.dispose();
  }

  void clear() {
    _queuedSend = null;
    _releaseHold();
    _items.forEach(_drop);
    _items.clear();
    _spoilers.clear();
    _refusal = null;
    _syncReading();
    notifyListeners();
  }

  Future<void> _runUpload(UploadingAttachment item) async {
    final UploadingAttachment(:localId, :filename, :body) = item;
    try {
      final attachment = await upload(
        body,
        filename,
        UploadReport.into(item, resumeKey: _resumeKey(localId)),
      );
      if (_isStaged(attachment.id)) {
        // Content addressing: the same bytes came back as an id already here.
        remove(localId);
        _duplicateRefusal(attachment.filename);
        return;
      }
      _replace(
        localId,
        UploadedAttachment(
          localId: localId,
          // The server's own name: content addressing can answer with a different one.
          filename: attachment.filename,
          body: body,
          attachment: attachment,
        ),
      );
      _swapIn(localId, attachment);
    } on api.UploadCancelled catch (_) {
      api.AppLog.debug(api.LogTag.media, 'An upload was cancelled');
      return;
    } on Object catch (e) {
      onFailure?.call(filename, e);
      _replace(
        localId,
        FailedAttachment(
          localId: localId,
          filename: filename,
          body: body,
          message: e is api.ApiException
              ? describeApiFailure('attach the file', e)
              : 'Could not attach the file.',
        ),
      );
    }
  }

  /// A no-op if [localId] was removed while its upload was still in flight.
  void _replace(String localId, StagedAttachment next) {
    final index = _items.indexWhere((a) => a.localId == localId);
    if (index == -1) return;
    final finished = _items[index];
    if (finished is UploadingAttachment) finished.release();
    _items[index] = next;
    _syncReading();
    notifyListeners();
  }
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'dart:math' as math;
import 'exceptions.dart';
import 'logging/app_log.dart';
import 'models.dart';
import 'upload_failures.dart';
import 'upload_part_sizer.dart';
import 'upload_session_calls.dart';
import 'upload_source.dart';
import 'upload_uplink.dart';
import 'uuid_v7.dart';
import 'client.dart';

export 'upload_uplink.dart' show kUploadSessionThreshold;

/// The largest part; sizing adapts below it and the server's own ceiling applies on top.
const kUploadPartBytes = 16 * 1024 * 1024;

const _uploadSessionCapability = 'upload_sessions';

/// How long an upload keeps retrying without moving forward. Long enough to
/// ride out a redeploy, a router restart or a laptop changing networks.
const kUploadStallLimit = Duration(minutes: 10);

/// Whether a file of [length] bytes should be sent in sessions: only a server
/// that advertises them, and only past the size where one request is risky.
bool usesUploadSessions({
  required int length,
  required List<String>? capabilities,
  int threshold = kUploadSessionThreshold,
}) =>
    length > threshold &&
    (capabilities?.contains(_uploadSessionCapability) ?? false);

Duration _defaultBackoff(int attempt) => Duration(
      milliseconds: math.min(500 * (1 << math.min(attempt - 1, 6)), 30000),
    );

/// Large uploads in resumable parts, for a path that cannot carry them whole.
extension SlimmApiUploadSessions on SlimmApi {
  /// Uploads [source] in one request, or in resumable parts when the server
  /// offers them and one request might not finish before a proxy's read
  /// timeout: past [sessionThreshold] while the link's speed is unknown, past
  /// what [kSingleRequestBudget] carries once it is measured. A single request
  /// cut on the way (a timeout, a 502, a 408) is sent again as a session.
  /// [capabilities] null means the caller could not learn them, so they are
  /// asked for here, patiently, when a session is wanted.
  ///
  /// A failed part is retried, after asking the server how much it holds,
  /// until [stallLimit] passes with no progress; [onRetrying] reports when a
  /// retry starts and when progress resumes, and [onProgress] then goes back
  /// to what the server holds. Giving up on a failure that could still
  /// recover keeps the session under [resumeKey], so a later call with the
  /// same key carries on from where it stopped. Cancelling through [cancel],
  /// or a failure that cannot recover, discards it.
  /// Parts are sized from measured throughput so each takes about 15 s, up to
  /// [partBytes]; a part the proxy cuts (502, 504, 408, a timeout) is resent
  /// smaller from the server's offset. [sessionThreshold], [partBytes],
  /// [backoff], [stallLimit] and [now] are there for tests to shrink.
  Future<Attachment> uploadAttachmentAuto(
    UploadSource source, {
    required int length,
    required List<String>? capabilities,
    String? filename,
    String? channelId,
    void Function(int sent)? onProgress,
    void Function(bool retrying)? onRetrying,
    UploadCancelToken? cancel,
    String? resumeKey,
    int sessionThreshold = kUploadSessionThreshold,
    int partBytes = kUploadPartBytes,
    Duration Function(int attempt) backoff = _defaultBackoff,
    Duration stallLimit = kUploadStallLimit,
    DateTime Function()? now,
  }) async {
    retryDirectRoute();
    Future<List<String>?> known() async =>
        capabilities ??
        await _patiently(
          () async => (await version()).capabilities,
          cancel: cancel,
          backoff: backoff,
          stallLimit: stallLimit,
        );
    Future<Attachment> resumable(void Function(int sent)? onProgress) =>
        link.uploadSessions.run(
          () => _uploadResumable(
            source,
            length: length,
            filename: filename,
            channelId: channelId,
            onProgress: onProgress,
            onRetrying: onRetrying,
            cancel: cancel,
            resumeKey: resumeKey,
            backoff: backoff,
            stallLimit: stallLimit,
            partBytes: partBytes,
            now: now,
          ),
          cancel: cancel,
        );
    Future<Attachment> whole() => _sendWhole(
          source,
          length: length,
          filename: filename,
          channelId: channelId,
          onProgress: onProgress,
          cancel: cancel,
        );

    final limit = singleRequestLimit(
      bytesPerSecond: link.uplink.bytesPerSecond,
      unknown: sessionThreshold,
    );
    if (length > limit) {
      final sessions = usesUploadSessions(
        length: length,
        capabilities: await known(),
        threshold: limit,
      );
      return sessions ? resumable(onProgress) : whole();
    }
    try {
      return await whole();
    } on ApiException catch (e, stack) {
      if (!sessionMightRecover(e)) rethrow;
      final List<String>? offered;
      try {
        offered = await known();
      } on ApiException {
        Error.throwWithStackTrace(e, stack);
      }
      if (!usesUploadSessions(
          length: length, capabilities: offered, threshold: 0)) {
        rethrow;
      }
      AppLog.info(
          LogTag.net, 'A single upload failed ($e); sending it in parts');
      onRetrying?.call(true);
      onProgress?.call(0);
      var resumed = false;
      return resumable((sent) {
        if (!resumed) onRetrying?.call(false);
        resumed = true;
        onProgress?.call(sent);
      });
    }
  }

  /// Discards the session kept under [resumeKey], for a file removed rather
  /// than retried, so it does not hold server disk until the daily sweep.
  void abandonUpload(String resumeKey) {
    final id = link.resumableUploads.remove(resumeKey);
    if (id != null) discardUploadSession(id);
  }

  /// One request, timed to the server's answer so the next file's route
  /// choice knows how fast this link really is.
  Future<Attachment> _sendWhole(
    UploadSource source, {
    required int length,
    required String? filename,
    required String? channelId,
    required void Function(int sent)? onProgress,
    required UploadCancelToken? cancel,
  }) async {
    final watch = Stopwatch()..start();
    final attachment = await uploadAttachmentStream(
      source.open,
      length: length,
      filename: filename,
      channelId: channelId,
      onProgress: onProgress,
      cancel: cancel,
    );
    link.uplink.record(length, watch.elapsed);
    return attachment;
  }

  /// Runs [action], retrying a failure that could recover until [stallLimit].
  Future<T> _patiently<T>(
    Future<T> Function() action, {
    required UploadCancelToken? cancel,
    required Duration Function(int attempt) backoff,
    required Duration stallLimit,
  }) async {
    final started = DateTime.now();
    var attempt = 0;
    while (true) {
      cancel?.throwIfCancelled();
      try {
        return await action();
      } on ApiException catch (e) {
        if (classifyUploadFailure(e) != UploadFailure.transient ||
            DateTime.now().difference(started) > stallLimit) {
          rethrow;
        }
        await Future<void>.delayed(backoff(++attempt));
      }
    }
  }

  /// Keeps session [id] under [resumeKey] after a failure that could still
  /// recover, and discards it otherwise.
  void _settle(String id, Object error, String? resumeKey) {
    final recoverable = error is ApiException &&
        classifyUploadFailure(error) == UploadFailure.transient;
    if (resumeKey != null && recoverable) {
      link.resumableUploads[resumeKey] = id;
    } else {
      discardUploadSession(id);
    }
  }

  Future<Attachment> _uploadResumable(
    UploadSource source, {
    required int length,
    String? filename,
    String? channelId,
    void Function(int sent)? onProgress,
    void Function(bool retrying)? onRetrying,
    UploadCancelToken? cancel,
    String? resumeKey,
    required Duration Function(int attempt) backoff,
    required Duration stallLimit,
    required int partBytes,
    DateTime Function()? now,
  }) async {
    final sizer = PartSizer(ceiling: partBytes, now: now);
    // One id per session, the same across retries, so a create whose answer was lost is not a second session.
    Future<UploadSession> create() async {
      final id = newUuidV7();
      try {
        return await _patiently(
          () => createUploadSession(id, filename, length, channelId),
          cancel: cancel,
          backoff: backoff,
          stallLimit: stallLimit,
        );
      } catch (error) {
        // A refusal opened nothing; a lost or abandoned answer may have.
        final refused = error is ApiException &&
            classifyUploadFailure(error) != UploadFailure.transient;
        if (!refused) _settle(id, error, resumeKey);
        rethrow;
      }
    }

    final kept =
        resumeKey == null ? null : link.resumableUploads.remove(resumeKey);
    var session = await _resumeOrCreate(
      kept,
      length,
      create,
      resumeKey: resumeKey,
      cancel: cancel,
      backoff: backoff,
      stallLimit: stallLimit,
    );
    try {
      for (var restarted = false;; restarted = true) {
        try {
          return await _drive(
            session,
            source,
            length: length,
            channelId: channelId,
            onProgress: onProgress,
            onRetrying: onRetrying,
            cancel: cancel,
            backoff: backoff,
            stallLimit: stallLimit,
            sizer: sizer,
          );
        } catch (error) {
          // The server lost the session (swept, or its disk was reset): start over once.
          final gone = error is ApiException &&
              classifyUploadFailure(error) == UploadFailure.gone;
          if (!gone || restarted) {
            _settle(session.id, error, resumeKey);
            rethrow;
          }
        }
        await source.close();
        session = await create();
      }
    } finally {
      await source.close();
    }
  }

  /// The kept session when the server still holds it for a file this size,
  /// else a fresh one. A failure that could recover is retried and then
  /// thrown with the session untouched, so a blip never costs the upload.
  Future<UploadSession> _resumeOrCreate(
    String? kept,
    int length,
    Future<UploadSession> Function() create, {
    required String? resumeKey,
    required UploadCancelToken? cancel,
    required Duration Function(int attempt) backoff,
    required Duration stallLimit,
  }) async {
    if (kept != null) {
      try {
        final held = await _patiently(
          () => getUploadSession(kept),
          cancel: cancel,
          backoff: backoff,
          stallLimit: stallLimit,
        );
        if (held.size == length) return held;
      } on ApiException catch (error, stack) {
        if (classifyUploadFailure(error) == UploadFailure.transient) {
          if (resumeKey != null) link.resumableUploads[resumeKey] = kept;
          rethrow;
        }
        AppLog.swallowed(
            LogTag.auth,
            'The earlier upload is gone or unusable; starting a fresh one',
            error,
            stack);
      }
      discardUploadSession(kept);
    }
    return create();
  }

  Future<Attachment> _drive(
    UploadSession session,
    UploadSource source, {
    required int length,
    required String? channelId,
    required void Function(int sent)? onProgress,
    required void Function(bool retrying)? onRetrying,
    required UploadCancelToken? cancel,
    required Duration Function(int attempt) backoff,
    required Duration stallLimit,
    required PartSizer sizer,
  }) async {
    final progress = _DriveProgress(session.offset, onRetrying);
    while (true) {
      cancel?.throwIfCancelled();
      try {
        if (progress.offset >= length) {
          final done = await completeUploadSession(session.id, channelId);
          progress.progressed();
          return done;
        }
        final take = sizer.take(
          remaining: length - progress.offset,
          limit: session.partMaxBytes,
        );
        await _sendNextPart(
            session, source, progress, take, cancel, onProgress);
        sizer.succeeded();
      } on ApiException catch (e) {
        cancel?.throwIfCancelled();
        sizer.failed(tooSlow: proxyCut(e));
        if (classifyUploadFailure(e) != UploadFailure.transient) rethrow;
        final delay = await _waitOutTransient(
          e,
          session.id,
          source,
          progress,
          stallLimit: stallLimit,
          backoff: backoff,
        );
        // Back to what the server holds: bytes a socket took are not bytes that arrived.
        onProgress?.call(progress.offset);
        if (delay == null) rethrow;
        await Future<void>.delayed(delay);
      }
    }
  }

  Future<void> _sendNextPart(
    UploadSession session,
    UploadSource source,
    _DriveProgress progress,
    int take,
    UploadCancelToken? cancel,
    void Function(int sent)? onProgress,
  ) async {
    final from = progress.offset;
    final watch = Stopwatch()..start();
    final after = await appendUploadPart(
      session.id,
      from,
      () => source.part(from, take, cancel: cancel),
      take,
      (sent) => onProgress?.call(from + sent),
      cancel,
    );
    if (after.offset <= from) {
      throw const TransportException('the server did not take the part');
    }
    link.uplink.record(after.offset - from, watch.elapsed);
    progress.offset = after.offset;
    progress.progressed();
  }

  /// The delay before the next attempt, or null once the stall limit is hit.
  Future<Duration?> _waitOutTransient(
    ApiException e,
    String sessionId,
    UploadSource source,
    _DriveProgress progress, {
    required Duration stallLimit,
    required Duration Function(int attempt) backoff,
  }) async {
    final now = DateTime.now();
    progress.markStalled(now);
    await source.close();
    final held = await _heldBytes(sessionId);
    if (held != null) progress.adoptHeld(held, now);
    if (now.difference(progress.stalledSince!) > stallLimit) return null;
    progress.failures++;
    if (e is RateLimitedException && e.retryAfter != null) return e.retryAfter;
    return backoff(progress.failures);
  }

  /// Where the server's copy ends, or null when it cannot be asked right now.
  Future<int?> _heldBytes(String id) async {
    try {
      return (await getUploadSession(id)).offset;
    } on ApiException catch (error, stack) {
      AppLog.swallowed(
          LogTag.auth,
          'Could not ask the server how much of the upload it holds; starting over',
          error,
          stack);
      return null;
    }
  }
}

/// Mutable bookkeeping for one upload drive loop.
class _DriveProgress {
  _DriveProgress(this.offset, this._onRetrying);

  int offset;
  int failures = 0;
  DateTime? stalledSince;
  final void Function(bool retrying)? _onRetrying;

  void progressed() {
    if (stalledSince != null) _onRetrying?.call(false);
    failures = 0;
    stalledSince = null;
  }

  void markStalled(DateTime now) {
    if (stalledSince == null) _onRetrying?.call(true);
    stalledSince ??= now;
  }

  void adoptHeld(int held, DateTime now) {
    if (held > offset) {
      stalledSince = now;
      failures = 0;
    }
    offset = held;
  }
}

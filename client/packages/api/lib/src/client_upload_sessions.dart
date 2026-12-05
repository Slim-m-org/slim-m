// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'dart:math' as math;
import 'exceptions.dart';
import 'logging/app_log.dart';
import 'logging/failure.dart';
import 'models.dart';
import 'upload_part_sizer.dart';
import 'upload_source.dart';
import 'client.dart';
import 'client_transport.dart';

/// Files above this go through upload sessions when the server offers them.
///
/// Low on purpose: at 25 KB/s a proxy's 60 s read timeout cuts one request
/// past about 1.5 MB, and a session resumes where a cut request would restart.
const kUploadSessionThreshold = 4 * 1024 * 1024;

/// The largest part; sizing adapts below it and the server's own ceiling applies on top.
const kUploadPartBytes = 16 * 1024 * 1024;

const _uploadSessionCapability = 'upload_sessions';
const _partSendDeadline = Duration(minutes: 5);

const _discardFailedMessage =
    'Could not discard an unfinished upload on the server; it will expire on its own';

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

/// A gateway answer, which is how a proxy reports it gave up on a slow body.
bool _proxyCut(ApiException e) =>
    e is ServerException && (e.statusCode == 502 || e.statusCode == 504);

enum _PartFailure { transient, gone, fatal }

_PartFailure _classify(ApiException e) => switch (e) {
      // A proxy answers 404 while the server behind it restarts.
      NotFoundException(:final unexplained) =>
        unexplained ? _PartFailure.transient : _PartFailure.gone,
      TransportException() ||
      ConflictException() ||
      RateLimitedException() ||
      UnavailableException() =>
        _PartFailure.transient,
      ServerException(:final statusCode) =>
        statusCode >= 500 && statusCode != 507
            ? _PartFailure.transient
            : _PartFailure.fatal,
      _ => _PartFailure.fatal,
    };

/// Large uploads in resumable parts, for a path that cannot carry them whole.
extension SlimmApiUploadSessions on SlimmApi {
  /// Uploads [source] in one request, or in resumable parts when the server
  /// offers them and [length] calls for it. [capabilities] null means the
  /// caller could not learn them, so they are asked for here, patiently.
  ///
  /// A failed part is retried, after asking the server how much it holds,
  /// until [stallLimit] passes with no progress; [onRetrying] reports when a
  /// retry starts and when progress resumes. Giving up on a failure that could
  /// still recover keeps the session under [resumeKey], so a later call with
  /// the same key carries on from where it stopped. Cancelling through
  /// [cancel], or a failure that cannot recover, discards it.
  /// Parts are sized from measured throughput so each takes about 15 s, up to
  /// [partBytes]; a part the proxy cuts (502, 504, a timeout) is resent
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
    final known = length > sessionThreshold
        ? capabilities ??
            await _patiently(
              () async => (await version()).capabilities,
              cancel: cancel,
              backoff: backoff,
              stallLimit: stallLimit,
            )
        : capabilities;
    final sessions = usesUploadSessions(
      length: length,
      capabilities: known,
      threshold: sessionThreshold,
    );
    if (!sessions) {
      return uploadAttachmentStream(
        source.open,
        length: length,
        filename: filename,
        channelId: channelId,
        onProgress: onProgress,
        cancel: cancel,
      );
    }
    return link.uploadSessions.run(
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
  }

  /// Discards the session kept under [resumeKey], for a file removed rather
  /// than retried, so it does not hold server disk until the daily sweep.
  void abandonUpload(String resumeKey) {
    final id = link.resumableUploads.remove(resumeKey);
    if (id == null) return;
    unawaited(_discardUploadSession(id)
        .catchError(ignoreError(LogTag.net, _discardFailedMessage)));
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
        if (_classify(e) != _PartFailure.transient ||
            DateTime.now().difference(started) > stallLimit) {
          rethrow;
        }
        await Future<void>.delayed(backoff(++attempt));
      }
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
    Future<UploadSession> create() => _patiently(
          () => _createUploadSession(filename, length, channelId),
          cancel: cancel,
          backoff: backoff,
          stallLimit: stallLimit,
        );
    final kept =
        resumeKey == null ? null : link.resumableUploads.remove(resumeKey);
    final first = await _resumeOrCreate(
      kept,
      length,
      create,
      resumeKey: resumeKey,
      cancel: cancel,
      backoff: backoff,
      stallLimit: stallLimit,
    );
    var session = first;
    var restarted = false;
    try {
      while (true) {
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
        } on ApiException catch (e) {
          // The server lost the session (swept, or its disk was reset): start over once.
          if (_classify(e) != _PartFailure.gone || restarted) rethrow;
          restarted = true;
          await source.close();
          session = await create();
        }
      }
    } on ApiException catch (e) {
      if (resumeKey != null && _classify(e) == _PartFailure.transient) {
        link.resumableUploads[resumeKey] = session.id;
      } else {
        unawaited(_discardUploadSession(session.id)
            .catchError(ignoreError(LogTag.net, _discardFailedMessage)));
      }
      rethrow;
    } catch (_) {
      unawaited(_discardUploadSession(session.id)
          .catchError(ignoreError(LogTag.net, _discardFailedMessage)));
      rethrow;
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
          () => _getUploadSession(kept),
          cancel: cancel,
          backoff: backoff,
          stallLimit: stallLimit,
        );
        if (held.size == length) return held;
      } on ApiException catch (error, stack) {
        if (_classify(error) == _PartFailure.transient) {
          if (resumeKey != null) link.resumableUploads[resumeKey] = kept;
          rethrow;
        }
        AppLog.swallowed(
            LogTag.auth,
            'The earlier upload is gone or unusable; starting a fresh one',
            error,
            stack);
      }
      unawaited(_discardUploadSession(kept)
          .catchError(ignoreError(LogTag.net, _discardFailedMessage)));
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
          final done = await _completeUploadSession(session.id, channelId);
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
        sizer.failed(tooSlow: _proxyCut(e));
        if (_classify(e) != _PartFailure.transient) rethrow;
        final delay = await _waitOutTransient(
          e,
          session.id,
          source,
          progress,
          stallLimit: stallLimit,
          backoff: backoff,
        );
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
    final after = await _appendUploadPart(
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
      return (await _getUploadSession(id)).offset;
    } on ApiException catch (error, stack) {
      AppLog.swallowed(
          LogTag.auth,
          'Could not ask the server how much of the upload it holds; starting over',
          error,
          stack);
      return null;
    }
  }

  Future<UploadSession> _createUploadSession(
    String? filename,
    int size,
    String? channelId,
  ) async {
    final json = await send(
      'POST',
      '/attachments/uploads',
      body: {
        if (filename != null) 'filename': filename,
        'size': size,
        if (channelId != null) 'channel_id': channelId,
      },
    );
    return decodeShape(
        json, 'POST /attachments/uploads', UploadSession.fromJson);
  }

  Future<UploadSession> _getUploadSession(String id) async {
    final json = await send('GET', '/attachments/uploads/$id');
    return decodeShape(
      json,
      'GET /attachments/uploads/$id',
      UploadSession.fromJson,
    );
  }

  Future<UploadSession> _appendUploadPart(
    String id,
    int offset,
    Stream<List<int>> Function() open,
    int length,
    void Function(int sent) onProgress,
    UploadCancelToken? cancel,
  ) async {
    final response = await sendStreamed(
      'PUT',
      '/attachments/uploads/$id',
      open: open,
      length: length,
      query: {'offset': '$offset'},
      onProgress: onProgress,
      sendDeadline: _partSendDeadline,
      cancel: cancel,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw errorFor(response);
    }
    return decodeShape(
      decodeJsonReply(response, 'PUT /attachments/uploads/$id'),
      'PUT /attachments/uploads/$id',
      UploadSession.fromJson,
    );
  }

  Future<void> _discardUploadSession(String id) =>
      send('DELETE', '/attachments/uploads/$id', expectNoContent: true);

  Future<Attachment> _completeUploadSession(
      String id, String? channelId) async {
    final json = await send(
      'POST',
      '/attachments/uploads/$id/complete',
      query: channelId == null ? null : {'channel_id': channelId},
      deadline: uploadAnswerDeadline,
    );
    return decodeShape(
      json,
      'POST /attachments/uploads/$id/complete',
      Attachment.fromJson,
    );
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

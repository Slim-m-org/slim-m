// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Sends an open upload session part by part until the server holds the whole
/// file, then completes it; a failed part resumes from the server's offset.
library;

import 'client.dart';
import 'exceptions.dart';
import 'logging/app_log.dart';
import 'models.dart';
import 'upload_failures.dart';
import 'upload_part_sizer.dart';
import 'upload_session_calls.dart';
import 'upload_source.dart';

/// Where one upload says how far it got. The server's copy and what the
/// network has taken are told apart: a socket and the proxies after it
/// buffer far ahead of a slow link, so only an acknowledged part is progress
/// the server holds, and the bytes in flight beyond it are only sending.
class UploadReporter {
  UploadReporter({
    void Function(int sent)? onProgress,
    void Function(int sending)? onSending,
    this.onRetrying,
  })  : _onProgress = onProgress,
        _onSending = onSending;

  final void Function(int sent)? _onProgress;
  final void Function(int sending)? _onSending;
  final void Function(bool retrying)? onRetrying;
  bool _retryingUntilMoved = false;

  /// What the server holds, at the start or after a failed part; no movement.
  void held(int bytes) {
    _onProgress?.call(bytes);
    _onSending?.call(bytes);
  }

  /// The server acknowledged holding [bytes].
  void acked(int bytes) {
    _moved();
    held(bytes);
  }

  /// The network has taken [bytes] of the file, ahead of what is acknowledged.
  void sending(int bytes) {
    _moved();
    _onSending?.call(bytes);
  }

  /// One plain request has handed [bytes] to the network; it has no
  /// acknowledgement before its answer, so this is all there is to show.
  void whole(int bytes) {
    _moved();
    held(bytes);
  }

  /// A cut plain request goes again as a session: retrying until it moves.
  void restartingAsSession() {
    onRetrying?.call(true);
    held(0);
    _retryingUntilMoved = true;
  }

  void _moved() {
    if (!_retryingUntilMoved) return;
    _retryingUntilMoved = false;
    onRetrying?.call(false);
  }
}

/// How a drive loop is stopped and paced: cancellation, retry delays, and how
/// long it may go without progress.
class UploadRetry {
  const UploadRetry({
    required this.cancel,
    required this.backoff,
    required this.stallLimit,
  });

  final UploadCancelToken? cancel;
  final Duration Function(int attempt) backoff;
  final Duration stallLimit;
}

extension UploadSessionDrive on SlimmApi {
  /// Sends [session] from its offset to the end, then completes it.
  Future<Attachment> driveUploadSession(
    UploadSession session,
    UploadSource source, {
    required int length,
    required String? channelId,
    required UploadReporter report,
    required UploadRetry retry,
    required PartSizer sizer,
  }) async {
    final UploadRetry(:cancel, :backoff, :stallLimit) = retry;
    final progress = _DriveProgress(session.offset, report.onRetrying);
    report.held(session.offset);
    while (true) {
      cancel?.throwIfCancelled();
      try {
        if (progress.offset >= length) {
          final done = await completeUploadSession(session.id, channelId);
          link.uploadLedger.closed(session.id);
          progress.progressed();
          return done;
        }
        final take = sizer.take(
          remaining: length - progress.offset,
          limit: session.partMaxBytes,
        );
        await _sendNextPart(session, source, progress, take, cancel, report);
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
        report.held(progress.offset);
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
    UploadReporter report,
  ) async {
    final from = progress.offset;
    final watch = Stopwatch()..start();
    final after = await appendUploadPart(
      session.id,
      from,
      () => source.part(from, take, cancel: cancel),
      take,
      (sent) => report.sending(from + sent),
      cancel,
    );
    if (after.offset <= from) {
      throw const TransportException('the server did not take the part');
    }
    link.uplink.record(after.offset - from, watch.elapsed);
    progress.offset = after.offset;
    progress.progressed();
    report.acked(after.offset);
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

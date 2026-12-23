// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'dart:math' as math;
import 'exceptions.dart';
import 'logging/app_log.dart';
import 'logging/failure.dart';
import 'models.dart';
import 'upload_failures.dart';
import 'upload_part_sizer.dart';
import 'upload_session_calls.dart';
import 'upload_session_drive.dart';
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
/// that advertises them, and only past [threshold].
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

/// A server that ignored a create's voice mark: the clip goes as one request.
class _VoiceNotKept implements Exception {
  const _VoiceNotKept();
}

/// Large uploads in resumable parts, for a path that cannot carry them whole.
extension SlimmApiUploadSessions on SlimmApi {
  /// Uploads [source] in one plain request, or in a resumable session when
  /// the server offers them and a cut would cost more than a few seconds: past
  /// [sessionThreshold] while the link's speed is unknown, past what this
  /// file's share of the link carries in [kQuickRequestBudget] once it is
  /// measured. A session's first part is the whole file when that share
  /// carries it within [kSingleRequestBudget], so a cut one resumes from what
  /// the server kept rather than from the start. A plain request cut on the
  /// way (a timeout, a 502, a 408) is sent again as a session.
  /// [capabilities] null means the caller could not learn them, so they are
  /// asked for here, patiently, when a session is wanted.
  ///
  /// A failed part is retried, after asking the server how much it holds,
  /// until [stallLimit] passes with no progress; [onRetrying] reports when a
  /// retry starts and when progress resumes. [onProgress] reports what the
  /// server holds (for a plain request, what the network has taken, as it
  /// has no other measure) and [onSending] what the network has taken, ahead
  /// of it while a part is in flight. [onQueued] reports a wait for one of
  /// the client's session slots. Giving up on a failure that could still
  /// recover keeps the session under [resumeKey], so a later call with the
  /// same key carries on from where it stopped. Cancelling through [cancel],
  /// or a failure that cannot recover, discards it. [voice] marks the file as
  /// a voice message.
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
    VoiceInfo? voice,
    void Function(int sent)? onProgress,
    void Function(int sending)? onSending,
    void Function(bool retrying)? onRetrying,
    void Function(bool queued)? onQueued,
    UploadCancelToken? cancel,
    String? resumeKey,
    int sessionThreshold = kUploadSessionFloor,
    int partBytes = kUploadPartBytes,
    Duration Function(int attempt) backoff = _defaultBackoff,
    Duration stallLimit = kUploadStallLimit,
    DateTime Function()? now,
  }) async {
    retryDirectRoute();
    // Read before any wait: a sign-out while this one is queued must stop it too.
    final epoch = link.uploadEpoch;
    final report = UploadReporter(
      onProgress: onProgress,
      onSending: onSending,
      onRetrying: onRetrying,
    );
    Future<List<String>?> known() async =>
        capabilities ??
        await _patiently(
          () async => (await version()).capabilities,
          cancel: cancel,
          backoff: backoff,
          stallLimit: stallLimit,
        );
    Future<Attachment> whole() => _sendWhole(
          source,
          length: length,
          filename: filename,
          channelId: channelId,
          voice: voice,
          report: report,
          cancel: cancel,
        );
    Future<bool> offersParts(ApiException e, StackTrace stack) async {
      final List<String>? offered;
      try {
        offered = await known();
      } on ApiException {
        Error.throwWithStackTrace(e, stack);
      }
      return usesUploadSessions(
          length: length, capabilities: offered, threshold: 0);
    }

    Future<Attachment> resumable({int? firstPart, bool ahead = false}) async {
      Future<Attachment> session() => _uploadResumable(
            source,
            _SessionPlan(
              length: length,
              filename: filename,
              channelId: channelId,
              voice: voice,
              resumeKey: resumeKey,
              firstPart: firstPart,
              epoch: epoch,
            ),
            report: report,
            cancel: cancel,
            backoff: backoff,
            stallLimit: stallLimit,
            partBytes: partBytes,
            now: now,
          );
      try {
        // A clip is small and the server holds more sessions than the gate lets files take, so it never queues behind them.
        if (voice != null) return await session();
        return await link.uploadSessions.run(
          session,
          cancel: cancel,
          onQueued: onQueued,
          ahead: ahead,
        );
      } on _VoiceNotKept {
        return whole();
      }
    }

    final route = _UploadRoute(
      length: length,
      sessionThreshold: sessionThreshold,
      known: known,
      whole: whole,
      offersParts: offersParts,
      resumable: resumable,
      report: report,
    );
    return link.uplink.sharing(route.choose);
  }

  /// Discards the session kept under [resumeKey], for a file removed rather
  /// than retried, so it does not hold server disk until the daily sweep.
  void abandonUpload(String resumeKey) {
    final id = link.resumableUploads.remove(resumeKey);
    if (id != null) discardUploadSession(id);
  }

  /// Discards every session this run still holds open, for a sign-out that is
  /// about to end the token that could. Gives up after [timeout] and leaves
  /// the rest in the ledger, so a slow server never holds the sign-out.
  Future<void> discardOpenUploads({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    link.uploadEpoch++;
    final ids = link.uploadLedger.openThisRun;
    if (ids.isEmpty) return;
    try {
      await Future.wait([
        for (final id in ids)
          discardUploadSessionNow(id).catchError(ignoreError(
              LogTag.net, 'Could not discard an upload at sign-out')),
      ]).timeout(timeout);
    } on TimeoutException catch (error, stack) {
      AppLog.swallowed(
          LogTag.net,
          'Upload sessions were still open when sign-out stopped waiting',
          error,
          stack);
    }
  }

  /// Discards the sessions an earlier run of this client left open, when it
  /// quit or crashed mid-upload: nothing can resume them, since a staged file
  /// does not outlive its run. Call once a run, from the one instance sharing
  /// the ledger; a failure leaves the rest for the next run.
  Future<void> discardLeftoverUploads() async {
    for (final id in await link.uploadLedger.leftovers()) {
      try {
        await discardUploadSessionNow(id);
      } on ApiException catch (error, stack) {
        AppLog.swallowed(LogTag.net,
            'Could not discard an upload an earlier run left', error, stack);
        return;
      }
    }
  }

  /// One request, timed to the server's answer so the next file's route
  /// choice knows how fast this link really is.
  Future<Attachment> _sendWhole(
    UploadSource source, {
    required int length,
    required String? filename,
    required String? channelId,
    required VoiceInfo? voice,
    required UploadReporter report,
    required UploadCancelToken? cancel,
  }) async {
    final watch = Stopwatch()..start();
    final attachment = await uploadAttachmentStream(
      source.open,
      length: length,
      meta: AttachmentMeta(
          filename: filename, channelId: channelId, voice: voice),
      onProgress: report.whole,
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
    UploadSource source,
    _SessionPlan plan, {
    required UploadReporter report,
    required UploadCancelToken? cancel,
    required Duration Function(int attempt) backoff,
    required Duration stallLimit,
    required int partBytes,
    DateTime Function()? now,
  }) async {
    final _SessionPlan(:length, :resumeKey) = plan;
    final sizer =
        PartSizer(ceiling: partBytes, first: plan.firstPart, now: now);
    final kept =
        resumeKey == null ? null : link.resumableUploads.remove(resumeKey);
    final retry = UploadRetry(
      cancel: cancel,
      backoff: backoff,
      stallLimit: stallLimit,
    );
    Future<UploadSession> create() {
      // A sign-out discards the open sessions; a new one would outlive the token.
      if (link.uploadEpoch != plan.epoch) throw const UploadCancelled();
      return _createSession(plan, retry);
    }

    final session = await _resumeOrCreate(
      kept,
      length,
      create,
      resumeKey: resumeKey,
      cancel: cancel,
      backoff: backoff,
      stallLimit: stallLimit,
    );
    try {
      return await _driveRestarting(
        session,
        source,
        plan,
        report: report,
        retry: retry,
        sizer: sizer,
        create: create,
      );
    } finally {
      await source.close();
    }
  }

  /// Drives [first]; a session the server lost (swept, or its disk was reset) is recreated once.
  Future<Attachment> _driveRestarting(
    UploadSession first,
    UploadSource source,
    _SessionPlan plan, {
    required UploadReporter report,
    required UploadRetry retry,
    required PartSizer sizer,
    required Future<UploadSession> Function() create,
  }) async {
    var session = first;
    for (var restarted = false;; restarted = true) {
      try {
        return await driveUploadSession(
          session,
          source,
          length: plan.length,
          channelId: plan.channelId,
          report: report,
          retry: retry,
          sizer: sizer,
        );
      } catch (error) {
        final gone = error is ApiException &&
            classifyUploadFailure(error) == UploadFailure.gone;
        if (!gone || restarted) {
          _settle(session.id, error, plan.resumeKey);
          rethrow;
        }
        link.uploadLedger.closed(session.id);
      }
      await source.close();
      session = await create();
    }
  }

  /// One id per session, the same across retries, so a create whose answer was lost is not a second session.
  Future<UploadSession> _createSession(
      _SessionPlan plan, UploadRetry retry) async {
    final id = newUuidV7();
    link.uploadLedger.opened(id);
    try {
      final session = await _patiently(
        () => createUploadSession(
            id, plan.filename, plan.length, plan.channelId,
            voice: plan.voice),
        cancel: retry.cancel,
        backoff: retry.backoff,
        stallLimit: retry.stallLimit,
      );
      if (plan.voice != null && !session.voice) throw const _VoiceNotKept();
      return session;
    } catch (error) {
      // A refusal opened nothing; a lost or abandoned answer may have.
      final refused = error is ApiException &&
          classifyUploadFailure(error) != UploadFailure.transient;
      if (refused) {
        link.uploadLedger.closed(id);
      } else {
        _settle(id, error, error is _VoiceNotKept ? null : plan.resumeKey);
      }
      rethrow;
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
      } on UploadCancelled {
        discardUploadSession(kept);
        rethrow;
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
}

void _logSessionChoice(int length, int oneBody, int others, double? share) {
  final shape = length <= oneBody ? 'as one part' : 'in parts';
  final speed = share == null ? 'an unmeasured link' : '${share.round()} B/s';
  AppLog.debug(
      LogTag.net,
      'Uploading $length bytes in a session $shape, '
      'beside $others other uploads, at a share of $speed');
}

/// Picks plain request or session for one file once the link's share is known.
class _UploadRoute {
  const _UploadRoute({
    required this.length,
    required this.sessionThreshold,
    required this.known,
    required this.whole,
    required this.offersParts,
    required this.resumable,
    required this.report,
  });

  final int length;
  final int sessionThreshold;
  final Future<List<String>?> Function() known;
  final Future<Attachment> Function() whole;
  final Future<bool> Function(ApiException e, StackTrace stack) offersParts;
  final Future<Attachment> Function({int? firstPart, bool ahead}) resumable;
  final UploadReporter report;

  Future<Attachment> choose(double? share, int others) async {
    final quick =
        quickRequestLimit(bytesPerSecond: share, unknown: sessionThreshold);
    if (length > quick) return _large(share, others);
    try {
      return await whole();
    } on ApiException catch (e, stack) {
      if (!sessionMightRecover(e) || !await offersParts(e, stack)) rethrow;
      AppLog.info(
          LogTag.net, 'A single upload failed ($e); sending it in parts');
      report.restartingAsSession();
      // It was sending already, so it waits for a session slot ahead of files that were not.
      return resumable(ahead: true);
    }
  }

  Future<Attachment> _large(double? share, int others) async {
    final offered = usesUploadSessions(
        length: length, capabilities: await known(), threshold: 0);
    if (!offered) return whole();
    final oneBody = singleRequestLimit(
      bytesPerSecond: share,
      unknown: kUploadSessionThreshold ~/ (others + 1),
    );
    _logSessionChoice(length, oneBody, others, share);
    return resumable(firstPart: length <= oneBody ? length : null);
  }
}

/// What one resumable upload sends and where; [firstPart] sizes its first
/// part, or null for the probe that measures the link.
class _SessionPlan {
  const _SessionPlan({
    required this.length,
    required this.filename,
    required this.channelId,
    required this.voice,
    required this.resumeKey,
    required this.firstPart,
    required this.epoch,
  });

  final int length;
  final String? filename;
  final String? channelId;
  final VoiceInfo? voice;
  final String? resumeKey;
  final int? firstPart;

  /// [ApiLink.uploadEpoch] when the upload was asked for; a sign-out since then ends it.
  final int epoch;
}

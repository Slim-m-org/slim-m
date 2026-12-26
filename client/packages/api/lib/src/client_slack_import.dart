// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Sending a server the export file of a Slack workspace. Everything after
/// that is `client_discord_import.dart`.
library;

import 'dart:async';
import 'dart:math' as math;

import 'client.dart';
import 'client_attachments.dart';
import 'client_transport.dart';
import 'exceptions.dart';
import 'logging/app_log.dart';
import 'models.dart';
import 'upload_failures.dart';
import 'upload_part_sizer.dart';
import 'upload_source.dart';

/// The capability of a server that can copy from Slack.
const slackImport = 'slack_import';

const _part = '/slack-import/file';
const _partSendDeadline = Duration(minutes: 5);
const _partCeiling = 8 * 1024 * 1024;

extension SlimmApiSlackImport on SlimmApi {
  /// Announces a file, whose parts [sendSlackExport] then sends.
  Future<DiscordImport> beginSlackImport({
    required String fileName,
    required int size,
  }) async {
    final json = await send(
      'POST',
      '/slack-import',
      body: {'file_name': fileName, 'size': size},
    );
    return DiscordImport.fromJson(json as Map<String, dynamic>);
  }

  /// Sends the file of [import] from where the server's copy of it ends. A lost
  /// connection is waited out for as long as it takes; [cancel] or a refusal ends it.
  Future<void> sendSlackExport(
    DiscordImport import,
    UploadSource source, {
    void Function(int sent)? onProgress,
    void Function(bool retrying)? onRetrying,
    UploadCancelToken? cancel,
    Duration Function(int attempt) backoff = _backoff,
  }) =>
      _Sending(
        this,
        import,
        source,
        onProgress: onProgress,
        onRetrying: onRetrying,
        cancel: cancel,
        backoff: backoff,
      ).run();

  /// What the server has of the file; null once the copy with this id waits for none.
  Future<SlackExport?> _heldBy(String id) async {
    final now = (await getDiscordImport()).import;
    final waits = now?.id == id && now?.state == DiscordImportState.waiting;
    return waits ? now!.export : null;
  }

  Future<SlackExport?> _sendPart(
    SlackExport export,
    UploadSource source,
    PartSizer sizer,
    void Function(int sent)? onProgress,
    UploadCancelToken? cancel,
  ) async {
    final from = export.received;
    final length = sizer.take(
      remaining: export.size - from,
      limit: export.partMaxBytes,
    );
    final response = await sendStreamed(
      'PUT',
      _part,
      open: () => source.part(from, length, cancel: cancel),
      length: length,
      query: {'offset': '$from'},
      onProgress: (sent) => onProgress?.call(from + sent),
      sendDeadline: _partSendDeadline,
      stallDeadline: kUploadStallDeadline,
      cancel: cancel,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw errorFor(response);
    }
    final json = decodeJsonReply(response, 'PUT', _part);
    return decodeShape(json, 'PUT $_part', DiscordImport.fromJson).export;
  }
}

/// One file on its way, part after part.
class _Sending {
  _Sending(
    this._api,
    this._import,
    this._source, {
    required this.onProgress,
    required this.onRetrying,
    required this.cancel,
    required this.backoff,
  }) : _export = _import.export;

  final SlimmApi _api;
  final DiscordImport _import;
  final UploadSource _source;
  final void Function(int sent)? onProgress;
  final void Function(bool retrying)? onRetrying;
  final UploadCancelToken? cancel;
  final Duration Function(int attempt) backoff;

  final _sizer = PartSizer(ceiling: _partCeiling);
  SlackExport? _export;
  var _failures = 0;

  Future<void> run() async {
    try {
      for (var next = _next; next != null; next = _next) {
        cancel?.throwIfCancelled();
        try {
          await _send(next);
        } on ApiException catch (error, stack) {
          cancel?.throwIfCancelled();
          _sizer.failed(tooSlow: proxyCut(error));
          if (classifyUploadFailure(error) != UploadFailure.transient) rethrow;
          await _waitOut(error, stack);
        }
      }
    } finally {
      await _source.close();
    }
  }

  /// Where the next part goes; null when there is nothing left to send.
  SlackExport? get _next => switch (_export) {
        final export? when !export.isWhole => export,
        _ => null,
      };

  Future<void> _send(SlackExport last) async {
    if (_failures > 0) await _catchUp(last.received);
    final next = _next;
    if (next == null) return;
    _export = await _api._sendPart(next, _source, _sizer, onProgress, cancel);
    _sizer.succeeded();
    if (_failures > 0) onRetrying?.call(false);
    _failures = 0;
    onProgress?.call(_export?.received ?? _import.export!.size);
  }

  /// A part may have arrived although its answer did not.
  Future<void> _catchUp(int from) async {
    _export = await _api._heldBy(_import.id);
    if (_export?.received == from) return;
    await _source.close();
    _failures = 1;
  }

  Future<void> _waitOut(ApiException error, StackTrace stack) async {
    AppLog.swallowed(
      LogTag.net,
      'A part of the export did not arrive; trying again',
      error,
      stack,
    );
    if (_failures == 0) onRetrying?.call(true);
    _failures++;
    await _source.close();
    final wait = switch (error) {
      RateLimitedException(:final retryAfter?) => retryAfter,
      _ => backoff(_failures),
    };
    await Future.any<void>([
      Future<void>.delayed(wait),
      if (cancel case final cancel?) cancel.whenCancelled,
    ]);
  }
}

Duration _backoff(int attempt) =>
    Duration(seconds: math.min(30, 1 << math.min(attempt, 5)));

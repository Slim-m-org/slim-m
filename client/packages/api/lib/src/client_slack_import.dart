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
  }) async {
    var export = import.export;
    final sizer = PartSizer(ceiling: _partCeiling);
    var failures = 0;
    try {
      while (export != null && !export.isWhole) {
        cancel?.throwIfCancelled();
        final from = export.received;
        try {
          if (failures > 0) {
            export = await _heldBy(import.id);
            if (export == null || export.received != from) {
              await source.close();
              failures = 1;
              if (export == null || export.isWhole) break;
            }
          }
          export = await _sendPart(export, source, sizer, onProgress, cancel);
          sizer.succeeded();
          if (failures > 0) onRetrying?.call(false);
          failures = 0;
          onProgress?.call(export?.received ?? import.export!.size);
        } on ApiException catch (error, stack) {
          cancel?.throwIfCancelled();
          sizer.failed(tooSlow: proxyCut(error));
          if (classifyUploadFailure(error) != UploadFailure.transient) rethrow;
          AppLog.swallowed(
            LogTag.net,
            'A part of the export did not arrive; trying again',
            error,
            stack,
          );
          if (failures == 0) onRetrying?.call(true);
          failures++;
          await source.close();
          final wait = switch (error) {
            RateLimitedException(:final retryAfter?) => retryAfter,
            _ => backoff(failures),
          };
          await Future.any<void>([
            Future<void>.delayed(wait),
            if (cancel != null) cancel.whenCancelled,
          ]);
        }
      }
    } finally {
      await source.close();
    }
  }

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

Duration _backoff(int attempt) =>
    Duration(seconds: math.min(30, 1 << math.min(attempt, 5)));

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The resumable upload routes, one call each, for [SlimmApiUploadSessions].
library;

import 'dart:async';

import 'client.dart';
import 'client_attachments.dart';
import 'client_transport.dart';
import 'exceptions.dart';
import 'logging/app_log.dart';
import 'logging/failure.dart';
import 'models.dart';
import 'upload_source.dart';

const _partSendDeadline = Duration(minutes: 5);

const _discardFailedMessage =
    'Could not discard an unfinished upload on the server; the next run tries again';

extension UploadSessionCalls on SlimmApi {
  /// Opens session [id], or answers the one a lost earlier attempt opened.
  /// With [voice] it completes into a voice message.
  Future<UploadSession> createUploadSession(
    String id,
    String? filename,
    int size,
    String? channelId, {
    VoiceInfo? voice,
  }) async {
    final json = await send(
      'POST',
      '/attachments/uploads',
      body: {
        'id': id,
        if (filename != null) 'filename': filename,
        'size': size,
        if (channelId != null) 'channel_id': channelId,
        if (voice != null) ...{
          'voice': true,
          'duration_ms': voice.duration.inMilliseconds,
          'waveform': voice.waveform,
        },
      },
    );
    return decodeShape(
        json, 'POST /attachments/uploads', UploadSession.fromJson);
  }

  Future<UploadSession> getUploadSession(String id) async {
    final json = await send('GET', '/attachments/uploads/$id');
    return decodeShape(
      json,
      'GET /attachments/uploads/$id',
      UploadSession.fromJson,
    );
  }

  /// Sends one part; a part that stops moving for [kUploadStallDeadline]
  /// fails, so the upload resumes from the server's offset. [onProgress]
  /// counts bytes handed to the network, which the server may not hold yet.
  Future<UploadSession> appendUploadPart(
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
      stallDeadline: kUploadStallDeadline,
      cancel: cancel,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw errorFor(response);
    }
    return decodeShape(
      decodeJsonReply(response, 'PUT', '/attachments/uploads/$id'),
      'PUT /attachments/uploads/$id',
      UploadSession.fromJson,
    );
  }

  /// Drops session [id] in the background, so it stops holding server disk
  /// and the open-session cap; one that never opened answers 404, also fine.
  /// One that cannot be reached now stays in the ledger for the next run.
  void discardUploadSession(String id) => unawaited(
        discardUploadSessionNow(id)
            .catchError(ignoreError(LogTag.net, _discardFailedMessage)),
      );

  /// Drops session [id] and forgets it in the ledger once the server
  /// confirmed it gone; throws when the server could not be asked.
  Future<void> discardUploadSessionNow(String id) async {
    try {
      await send('DELETE', '/attachments/uploads/$id', expectNoContent: true);
    } on NotFoundException catch (e) {
      if (e.unexplained) rethrow;
    }
    link.uploadLedger.closed(id);
  }

  Future<Attachment> completeUploadSession(String id, String? channelId) async {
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

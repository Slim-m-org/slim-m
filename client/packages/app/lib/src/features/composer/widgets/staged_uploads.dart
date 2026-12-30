// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Running one staged file's upload to its outcome, and naming it across
/// retries so a resumable upload carries on where it stopped.
library;

import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../widgets/transfer_meter.dart';
import 'staged_attachment_model.dart';

class StagedUploads {
  StagedUploads({
    required this.upload,
    this.onFailure,
    this.onAbandon,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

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

  /// Told the resume key of a failed upload that was removed, not retried.
  final void Function(String resumeKey)? onAbandon;

  final DateTime Function() _clock;

  /// Keeps resume keys from two lists' `staged-1` apart.
  final int _instance = _nextInstance++;
  static int _nextInstance = 0;

  String _resumeKey(String localId) => '$_instance/$localId';

  UploadingAttachment uploading(
    String localId,
    String filename,
    AttachmentBody body,
  ) => UploadingAttachment(
    localId: localId,
    filename: filename,
    body: body,
    meter: TransferMeter(_clock),
  );

  /// What [item] became: uploaded, failed, or null once it was cancelled.
  Future<StagedAttachment?> run(UploadingAttachment item) async {
    final UploadingAttachment(:localId, :filename, :body) = item;
    try {
      final attachment = await upload(
        body,
        filename,
        UploadReport.into(item, resumeKey: _resumeKey(localId)),
      );
      return UploadedAttachment(
        localId: localId,
        // The server's own name: content addressing can answer with a different one.
        filename: attachment.filename,
        body: body,
        attachment: attachment,
      );
    } on api.UploadCancelled catch (_) {
      api.AppLog.debug(api.LogTag.media, 'An upload was cancelled');
      return null;
    } on Object catch (e) {
      onFailure?.call(filename, e);
      return FailedAttachment(
        localId: localId,
        filename: filename,
        body: body,
        message: e is api.ApiException
            ? describeApiFailure('attach the file', e)
            : 'Could not attach the file.',
      );
    }
  }

  /// Gives up the kept session of [a], for an explicit remove.
  void abandon(StagedAttachment a) {
    // A retry still waiting for a slot has not taken its kept session yet.
    if (a is FailedAttachment || a is UploadingAttachment) {
      onAbandon?.call(_resumeKey(a.localId));
    }
  }
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The upload, GIF and poll writes the composer widgets make, so none of them talks to REST.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';

/// A clip is held on the composer, so a dead link fails it soon rather than after the file limit.
const kVoiceUploadStallLimit = Duration(seconds: 30);

class ComposerActions {
  const ComposerActions(this._api);

  final SlimmApi _api;

  void abandonUpload(String resumeKey) => _api.abandonUpload(resumeKey);

  Future<Attachment> uploadAttachmentAuto(
    UploadSource source, {
    required int length,
    required List<String>? capabilities,
    String? filename,
    String? channelId,
    void Function(int sent)? onProgress,
    void Function(int sending)? onSending,
    void Function(bool queued)? onQueued,
    void Function(bool retrying)? onRetrying,
    UploadCancelToken? cancel,
    String? resumeKey,
  }) => _api.uploadAttachmentAuto(
    source,
    length: length,
    capabilities: capabilities,
    filename: filename,
    channelId: channelId,
    onProgress: onProgress,
    onSending: onSending,
    onQueued: onQueued,
    onRetrying: onRetrying,
    cancel: cancel,
    resumeKey: resumeKey,
  );

  /// Uploads a recorded clip as a voice message, resumable like any file: a
  /// send that fails partway carries on under [resumeKey] when sent again.
  Future<Attachment> uploadVoice(
    List<int> bytes, {
    required String filename,
    required String channelId,
    required VoiceInfo voice,
    required String resumeKey,
    List<String>? capabilities,
    UploadCancelToken? cancel,
    void Function(bool retrying)? onRetrying,
  }) => _api.uploadAttachmentAuto(
    UploadSource(open: () => Stream.value(bytes)),
    length: bytes.length,
    capabilities: capabilities,
    filename: filename,
    channelId: channelId,
    voice: voice,
    resumeKey: resumeKey,
    cancel: cancel,
    onRetrying: onRetrying,
    stallLimit: kVoiceUploadStallLimit,
  );

  Future<FetchedBytes> fetchAttachment(
    String attachmentId, {
    int? previewWidth,
    bool firstFrame = false,
  }) => _api.fetchAttachment(
    attachmentId,
    previewWidth: previewWidth,
    firstFrame: firstFrame,
  );

  Future<List<GifResult>> searchGifs(
    String query, {
    int? limit,
    String? channelId,
  }) => _api.searchGifs(query, limit: limit, channelId: channelId);

  Future<Attachment> selectGif(
    String gifId, {
    String? channelId,
    bool forStamp = false,
  }) => _api.selectGif(gifId, channelId: channelId, forStamp: forStamp);

  Future<Attachment> selectFavorite(
    String id, {
    String? channelId,
    bool forStamp = false,
  }) => _api.selectFavorite(id, channelId: channelId, forStamp: forStamp);

  Future<Message> sendPollMessage({
    required String channelId,
    required String id,
    required String question,
    required List<String> options,
    String? content,
    int? closeAt,
    bool ranked = false,
  }) => _api.sendPollMessage(
    channelId: channelId,
    id: id,
    question: question,
    options: options,
    content: content,
    closeAt: closeAt,
    ranked: ranked,
  );
}

final composerActionsProvider = Provider(
  (ref) => ComposerActions(ref.watch(apiProvider)),
);

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The default [AttachmentVideoSource]: every platform other than web. See
/// `attachment_video_source.dart` for why this differs from the web sibling.
library;

import 'package:media_kit/media_kit.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../media_relay/local_media_relay.dart';
import 'attachment_video_source.dart';

AttachmentVideoSource createAttachmentVideoSource() =>
    _NativeAttachmentVideoSource();

class _NativeAttachmentVideoSource implements AttachmentVideoSource {
  String? _openedToken;
  LocalMediaRelay? _relay;

  /// The relay before a reopen, kept until the player has moved off it.
  LocalMediaRelay? _retired;
  bool _disposed = false;

  @override
  Future<Media> open({
    required api.SlimmApi apiClient,
    required api.Attachment attachment,
    required void Function(double? progress) onProgress,
  }) async {
    final relay = await LocalMediaRelay.open(
      (range) => apiClient.openAttachmentDownload(attachment.id, range: range),
    );
    await apiClient.awaitTrust();
    _openedToken = apiClient.session.tokens?.accessToken;
    _retired?.close();
    _retired = _relay;
    _relay = relay;
    if (_disposed) dispose();
    return Media(relay.uri.toString());
  }

  @override
  bool isStale(api.SlimmApi apiClient) =>
      _openedToken != apiClient.session.tokens?.accessToken;

  @override
  void cancel() {}

  @override
  void dispose() {
    _disposed = true;
    _retired?.close();
    _relay?.close();
  }
}

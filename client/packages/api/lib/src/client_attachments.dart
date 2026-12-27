// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'action_name.dart';
import 'logging/log_scrub.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'exceptions.dart';
import 'models.dart';
import 'request_fate.dart';
import 'client.dart';
import 'client_transport.dart';
import 'web_session_flow.dart';
import 'upload_guard.dart';
import 'upload_send.dart';
import 'upload_source.dart';

/// How long an upload body may go without a byte moving before it fails: a
/// little past the server's own 15 s body timeout, which has ended the request
/// by then. A proxy can withhold that early answer while the body it waits on
/// is stalled (Go's HTTP server reads the rest of a body before it answers), so
/// the client stops waiting on its own and resumes from the server's offset.
const kUploadStallDeadline = Duration(seconds: 20);

/// The largest piece handed to the socket at once, so its backpressure paces
/// the body and progress and the stall timer see the link, not a memory copy.
const _bodyChunkBytes = 64 * 1024;

/// [body] in pieces of at most [_bodyChunkBytes], stopping at once when
/// [guard] gave up and counting each piece as movement.
Stream<List<int>> _watched(Stream<List<int>> body, UploadGuard guard) async* {
  try {
    await for (final chunk in body) {
      for (var at = 0; at < chunk.length; at += _bodyChunkBytes) {
        if (guard.stopped) return;
        guard.touch();
        final end = math.min(at + _bodyChunkBytes, chunk.length);
        yield at == 0 && end == chunk.length ? chunk : _slice(chunk, at, end);
      }
    }
  } on UploadCancelled {
    rethrow;
  } catch (e) {
    // Only the file feeds this stream, so a failure here is not the network's.
    throw UnreadableFileException('the file could not be read: $e');
  }
}

List<int> _slice(List<int> bytes, int start, int end) => bytes is Uint8List
    ? Uint8List.sublistView(bytes, start, end)
    : bytes.sublist(start, end);

String _waveformHex(VoiceInfo voice) =>
    voice.waveform.map((v) => v.toRadixString(16).padLeft(2, '0')).join();

/// What an upload says about its file: a name, the channel it is for, and
/// the voice details when it is a voice message.
class AttachmentMeta {
  const AttachmentMeta({this.filename, this.channelId, this.voice});

  final String? filename;
  final String? channelId;
  final VoiceInfo? voice;

  Map<String, String> toQuery() => {
        if (filename != null) 'filename': filename!,
        if (channelId != null) 'channel_id': channelId!,
        if (voice != null) ...{
          'voice': 'true',
          'duration_ms': '${voice!.duration.inMilliseconds}',
          'waveform': _waveformHex(voice!),
        },
      };
}

/// Attachments: upload bytes once, reference the returned id in
/// [SlimmApi.sendMessage], fetch them back. The `attachments` tag.
extension SlimmApiAttachments on SlimmApi {
  /// Uploads an attachment's raw [bytes]. Idempotent by content: uploading
  /// bytes that already exist returns the existing id rather than storing a
  /// second copy. An id never referenced by a message is reclaimed
  /// automatically after a day, so upload right before sending rather than
  /// far ahead of it.
  ///
  /// With [voice] the upload is marked as a voice message, and the server
  /// returns it with its length and waveform.
  Future<Attachment> uploadAttachment(
    List<int> bytes, {
    String? filename,
    String? channelId,
    VoiceInfo? voice,
  }) async {
    final json = await send(
      'POST',
      '/attachments',
      bytes: bytes,
      query: {
        if (filename != null) 'filename': filename,
        if (channelId != null) 'channel_id': channelId,
        if (voice != null) ...{
          'voice': 'true',
          'duration_ms': '${voice.duration.inMilliseconds}',
          'waveform': _waveformHex(voice),
        },
      },
    );
    return Attachment.fromJson(json as Map<String, dynamic>);
  }

  /// Uploads [length] bytes read from [open] without holding them in memory,
  /// calling [onProgress] with the running byte count as they are consumed.
  ///
  /// [open] is a factory, not a stream: the one-shot refresh-and-replay after
  /// a 401 has to read the body again from the start.
  ///
  /// The upload fails with a [TransportException] once [stallDeadline] passes
  /// with no byte moving, and stops with [UploadCancelled] when [cancel] trips.
  /// [meta] names the file and marks a voice message, as [uploadAttachment] does.
  Future<Attachment> uploadAttachmentStream(
    Stream<List<int>> Function() open, {
    required int length,
    AttachmentMeta meta = const AttachmentMeta(),
    void Function(int sent)? onProgress,
    UploadCancelToken? cancel,
    Duration stallDeadline = kUploadStallDeadline,
  }) async {
    final response = await sendStreamed(
      'POST',
      '/attachments',
      open: open,
      length: length,
      query: meta.toQuery(),
      onProgress: onProgress,
      cancel: cancel,
      stallDeadline: stallDeadline,
      answerDeadline: uploadAnswerDeadline,
    );
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decodeShape(
        decodeJsonReply(response, 'POST', '/attachments'),
        'POST /attachments',
        Attachment.fromJson,
      );
    }
    throw errorFor(response);
  }

  /// Sends a raw body read from [open] and answers the response unmapped, so
  /// the caller decides what a status means. Replays once after a 401.
  ///
  /// [sendDeadline] bounds the whole send and [stallDeadline] the gap between
  /// moving bytes: a stalled part has to fail so the uploader can resume from
  /// the server's offset. Either one, and [cancel], also abort the request.
  /// Once the body is out the server gets [answerDeadline] to reply.
  Future<http.Response> sendStreamed(
    String method,
    String path, {
    required Stream<List<int>> Function() open,
    required int length,
    Map<String, String>? query,
    void Function(int sent)? onProgress,
    Duration? sendDeadline,
    Duration? stallDeadline,
    Duration answerDeadline = transferDeadline,
    UploadCancelToken? cancel,
    bool isRetry = false,
  }) async {
    cancel?.throwIfCancelled();
    await awaitTrust();
    final refreshing = ensureAccessToken();
    if (refreshing != null) await refreshing;
    final token = session.tokens?.accessToken;
    final sentBy = session.tokens?.userId;
    if (token == null) throw const UnauthorizedException('not signed in');
    final guard = UploadGuard(
      stall: stallDeadline,
      total: sendDeadline,
      cancel: cancel,
    );
    final request = http.AbortableStreamedRequest(
      method,
      requestUri(path, query),
      abortTrigger: guard.abortTrigger,
    )
      ..contentLength = length
      ..headers['content-type'] = 'application/octet-stream'
      ..headers['authorization'] = 'Bearer $token';
    final http.Response response;
    try {
      final sending = sendUpload(
        link.client,
        request,
        _watched(open(), guard),
        abortTrigger: guard.abortTrigger,
        onProgress: (sent) {
          guard.touch();
          if (sent >= length) guard.rearm(answerDeadline);
          onProgress?.call(sent);
        },
      );
      final streamed = await guard.guard(sending);
      guard.dispose();
      response = await http.Response.fromStream(
        streamed,
      ).timeout(transferDeadline);
    } on UploadCancelled {
      rethrow;
    } on UnreadableFileException {
      rethrow;
    } on TimeoutException {
      throw TransportException('$method ${reducedPath(path)} got no answer',
          fate: fateOf(method));
    } catch (e) {
      throw TransportException(requestFailure(method, path, e),
          fate: fateOf(method, e));
    } finally {
      guard.dispose();
    }
    if (response.statusCode == 401 && !isRetry && session.tokens != null) {
      await refreshUnlessRotated(token, sentBy: sentBy);
      return sendStreamed(
        method,
        path,
        open: open,
        length: length,
        query: query,
        onProgress: onProgress,
        sendDeadline: sendDeadline,
        stallDeadline: stallDeadline,
        answerDeadline: answerDeadline,
        cancel: cancel,
        isRetry: true,
      );
    }
    return response;
  }

  /// Fetches an attachment's raw bytes. Requires viewing a channel that has a
  /// live message attaching it, checked across every channel that does,
  /// since content addressing means more than one message can share the
  /// same bytes.
  ///
  /// With [previewWidth] the server answers a smaller preview of a still image
  /// or the first frame of a gif where it can, and the original otherwise;
  /// read [FetchedBytes.contentType] rather than assuming which one came back.
  /// [firstFrame] also asks for the first frame of an animated webp or png.
  Future<FetchedBytes> fetchAttachment(
    String attachmentId, {
    int? previewWidth,
    bool firstFrame = false,
  }) =>
      fetchBytes(
        '/attachments/$attachmentId',
        query: previewWidth == null
            ? null
            : {'w': '$previewWidth', if (firstFrame) 'still': 'true'},
      );

  /// Opens an attachment as a stream, with no deadline on the body itself: a
  /// multi-gigabyte file legitimately takes longer than any whole-transfer
  /// deadline. Only the wait for the response headers is bounded here; the
  /// caller bounds the gap between chunks.
  ///
  /// With [original] the file as uploaded, where the space kept it. [range] is
  /// a `Range` header value, for a player that reads the file in pieces.
  Future<AttachmentDownload> openAttachmentDownload(
    String attachmentId, {
    bool original = false,
    String? range,
  }) =>
      openDownload(
        '/attachments/$attachmentId',
        original ? {'original': 'true'} : null,
        range: range,
      );

  /// Streams a GET with no body deadline and one token refresh on a 401.
  Future<AttachmentDownload> openDownload(
    String path,
    Map<String, String>? query, {
    String? range,
    bool isRetry = false,
  }) async {
    await awaitTrust();
    final refreshing = ensureAccessToken();
    if (refreshing != null) await refreshing;
    final token = session.tokens?.accessToken;
    final sentBy = session.tokens?.userId;
    if (token == null) throw const UnauthorizedException('not signed in');
    final uri = requestUri(path, query);
    Future<http.StreamedResponse> attempt() async {
      final request = http.Request('GET', uri)
        ..headers['authorization'] = 'Bearer $token';
      if (range != null) {
        // A range counts stored bytes, so the body must not come compressed.
        request.headers.addAll({'range': range, 'accept-encoding': 'identity'});
      }
      try {
        return await link.client.send(request).timeout(requestDeadline);
      } on TimeoutException {
        throw TransportException('GET ${reducedPath(path)} got no answer',
            fate: RequestFate.readOnly);
      } on http.ClientException catch (e) {
        throw ConnectionDroppedException(requestFailure('GET', path, e),
            fate: RequestFate.readOnly);
      } catch (e) {
        throw TransportException(requestFailure('GET', path, e),
            fate: RequestFate.readOnly);
      }
    }

    final response = await replayingDroppedSocket('GET', attempt);
    if (response.statusCode == 401 && !isRetry && session.tokens != null) {
      await response.stream.drain<void>();
      await refreshUnlessRotated(token, sentBy: sentBy);
      return openDownload(path, query, range: range, isRetry: true);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw errorFor(await http.Response.fromStream(response));
    }
    return AttachmentDownload(
      body: response.stream,
      contentType:
          response.headers['content-type'] ?? 'application/octet-stream',
      contentLength: response.contentLength,
      statusCode: response.statusCode,
      contentRange: response.headers['content-range'],
      acceptRanges: response.headers['accept-ranges'],
    );
  }

  /// The same endpoint [fetchAttachment] reads, for the web client's own
  /// progress-reporting fetch. Carries no token itself: this is only the
  /// address.
  Uri attachmentUrl(String attachmentId) =>
      requestUri('/attachments/$attachmentId', null);
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A GET to a media server that stays on that server.
library;

import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' show AttachmentDownload;

const int _maxRedirects = 3;

/// How long a media server may take to start answering a player's read.
const Duration kMediaAnswerDeadline = Duration(seconds: 10);

/// Sends a GET and follows a redirect only within the server it was sent to;
/// any other redirect is returned as it came.
Future<http.StreamedResponse> sameServerGet(
  http.Client client,
  Uri uri, {
  Map<String, String> headers = const {},
}) async {
  var at = uri;
  for (var hop = 0; ; hop++) {
    final request = http.Request('GET', at)
      ..followRedirects = false
      ..headers.addAll(headers);
    final response = await client.send(request);
    final location = response.headers['location'];
    if (response.statusCode < 300 ||
        response.statusCode >= 400 ||
        location == null ||
        hop == _maxRedirects) {
      return response;
    }
    final next = at.resolve(location);
    if (!_sameServer(at, next)) return response;
    await response.stream.drain<void>();
    at = next;
  }
}

/// Opens [uri] for a player that reads it in pieces; [range] is a `Range`
/// header value, and anything but the media itself throws, as does a server
/// that has not started answering by [deadline].
Future<AttachmentDownload> openSameServerMedia(
  http.Client client,
  Uri uri, {
  required Map<String, String> headers,
  String? range,
  Duration deadline = kMediaAnswerDeadline,
}) async {
  final answer = sameServerGet(
    client,
    uri,
    headers: {
      ...headers,
      // A range counts stored bytes, so the body must not come compressed.
      'accept-encoding': 'identity',
      if (range != null) 'range': range,
    },
  );
  final http.StreamedResponse response;
  try {
    response = await answer.timeout(deadline);
  } on TimeoutException {
    answer.then(_drop, onError: (_) {}).ignore();
    rethrow;
  }
  if (response.statusCode != 200 && response.statusCode != 206) {
    _drop(response);
    throw http.ClientException(
      'The media server answered ${response.statusCode}',
    );
  }
  return AttachmentDownload(
    body: response.stream,
    contentType: response.headers['content-type'] ?? 'application/octet-stream',
    contentLength: response.contentLength,
    statusCode: response.statusCode,
    contentRange: response.headers['content-range'],
    acceptRanges: response.headers['accept-ranges'],
  );
}

/// Lets go of an answer nobody will read, and its connection with it.
void _drop(http.StreamedResponse response) =>
    unawaited(response.stream.listen(null, onError: (_) {}).cancel());

/// The same host and port, or that host's move from http to https.
bool _sameServer(Uri from, Uri to) =>
    from.host == to.host &&
    (from.origin == to.origin ||
        (from.scheme == 'http' &&
            to.scheme == 'https' &&
            from.port == 80 &&
            to.port == 443));

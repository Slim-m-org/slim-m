// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A part whose link stops moving: the server ends it at its 15 s body
/// timeout, but a proxy in front can hold that answer back while it still
/// waits for the rest of the body, so the client stops on its own soon after
/// and resumes from the server's offset.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

const _length = 300 * 1000;

/// Reads the first part until [_stallAfter] bytes, then never reads or answers
/// again, keeping what arrived; every later request is served at once.
class _StallingServer {
  static const _stallAfter = 128 * 1024;
  var held = 0;
  final putOffsets = <int>[];

  http.StreamedResponse _json(Object body, [int status = 200]) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(body))),
        status,
        headers: {'content-type': 'application/json'},
      );

  Map<String, dynamic> _session() => {
        'id': 'up1',
        'size': _length,
        'offset': held,
        'part_max_bytes': 1 << 24,
        'expires_at': 0,
      };

  Future<http.StreamedResponse> handle(
    http.BaseRequest request,
    http.ByteStream body,
  ) async {
    final path = request.url.path;
    if (request.method == 'PUT') {
      putOffsets.add(int.parse(request.url.queryParameters['offset']!));
      final chunks = StreamIterator(body);
      if (putOffsets.length == 1) {
        while (held < _stallAfter && await chunks.moveNext()) {
          held += chunks.current.length;
        }
        return Completer<http.StreamedResponse>().future;
      }
      while (await chunks.moveNext()) {
        held += chunks.current.length;
      }
      return _json(_session());
    }
    if (request.method == 'POST' && path == '/attachments/uploads') {
      return _json(_session(), 201);
    }
    if (request.method == 'GET') return _json(_session());
    return _json({
      'id': 'done',
      'filename': 'a.bin',
      'content_type': 'application/octet-stream',
      'size': held,
    }, 201);
  }
}

/// [bytes] as a stream whose cancel completes in the fake clock's zone; a
/// plain one hands back a future of the root zone, which fake time never runs.
Stream<List<int>> _inThisZone(List<int> bytes) {
  final controller = StreamController<List<int>>(onCancel: () async {});
  controller
    ..add(bytes)
    ..close();
  return controller.stream;
}

void main() {
  test(
      'a part whose link stalls is given up on soon after the server would '
      'have ended it, and resumes from what the server holds', () {
    fakeAsync((async) {
      final server = _StallingServer();
      final api = SlimmApi(
        baseUrl: Uri.parse('http://localhost:8080'),
        session: SessionStore(
          tokens: const TokenPair(
            userId: 'u',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        ),
        httpClient: MockClient.streaming(server.handle),
      );
      final data = Uint8List(_length);
      Attachment? done;
      api
          .uploadAttachmentAuto(
            UploadSource(open: () => _inThisZone(data)),
            length: _length,
            capabilities: const ['upload_sessions'],
            sessionThreshold: 0,
            backoff: (_) => const Duration(milliseconds: 5),
          )
          .then((attachment) => done = attachment);

      async.elapse(const Duration(seconds: 25));

      expect(done?.id, 'done', reason: 'well before a 60 s proxy timeout');
      expect(server.putOffsets, [0, server.putOffsets[1]]);
      expect(server.putOffsets[1], greaterThan(0),
          reason: 'resumed, not resent');
      expect(server.held, _length);
    });
  });
}

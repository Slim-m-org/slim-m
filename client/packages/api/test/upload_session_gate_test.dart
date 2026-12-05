// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A message with many large photos must not open more sessions than the server allows.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_api/src/upload_session_gate.dart';
import 'package:test/test.dart';

const _mb = 1024 * 1024;

class _Server {
  var open = 0;
  var peak = 0;
  var created = 0;
  var completed = 0;
  var _next = 0;
  final _sizes = <String, int>{};
  final _held = <String, int>{};

  http.Response _json(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );

  Map<String, dynamic> _session(String id) => {
        'id': id,
        'size': _sizes[id],
        'offset': _held[id],
        'part_max_bytes': 16 * _mb,
        'expires_at': 0,
      };

  Future<http.Response> handle(http.Request r) async {
    final path = r.url.path;
    if (r.method == 'POST' && path == '/attachments/uploads') {
      final id = 'up${_next++}';
      _sizes[id] = (jsonDecode(r.body) as Map<String, dynamic>)['size'] as int;
      _held[id] = 0;
      created++;
      open++;
      if (open > peak) peak = open;
      return _json(_session(id), 201);
    }
    final id = path.split('/')[3];
    if (r.method == 'POST') {
      open--;
      completed++;
      return _json({
        'id': 'att$id',
        'filename': 'f.jpg',
        'content_type': 'image/jpeg',
        'size': _sizes[id],
      }, 201);
    }
    if (r.method == 'GET') return _json(_session(id));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _held[id] = _held[id]! + r.bodyBytes.length;
    return _json(_session(id));
  }
}

void main() {
  test('ten photos over the threshold never hold more than the cap open',
      () async {
    final server = _Server();
    final api = SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient(server.handle),
    );
    final done = await Future.wait([
      for (var i = 0; i < 10; i++)
        api.uploadAttachmentAuto(
          UploadSource(open: () => Stream.value(Uint8List(5 * _mb))),
          length: 5 * _mb,
          capabilities: const ['upload_sessions'],
          filename: 'f$i.jpg',
          backoff: (_) => Duration.zero,
        ),
    ]);
    expect(done, hasLength(10));
    expect(server.completed, 10);
    expect(server.peak, lessThanOrEqualTo(kMaxConcurrentUploadSessions));
  });
}

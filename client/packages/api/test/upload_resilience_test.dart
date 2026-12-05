// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Uploads on a link that drops, cuts and stalls: idempotent session creates,
/// the single-request fallback, a cut part, and progress that never runs
/// ahead of what the server holds.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

/// A server that keys sessions by the client's id, as the real one does.
class _Server {
  final sessions = <String, List<int>>{};
  final sizes = <String, int>{};
  final createIds = <String?>[];
  final calls = <String>[];

  /// Called with the 1-based create attempt; true loses that attempt's answer after it lands.
  bool Function(int attempt) loseCreateAnswer = (_) => false;

  /// Called with the 1-based PUT; may keep that many bytes and answer [putStatus].
  int? Function(int put) cutPut = (_) => null;
  int putStatus = 408;

  /// The status every single-request POST /attachments answers, or null to store it.
  int? singleStatus;

  var _creates = 0;
  var _puts = 0;

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json'});

  Map<String, dynamic> _session(String id) => {
        'id': id,
        'size': sizes[id],
        'offset': sessions[id]!.length,
        'part_max_bytes': 1 << 20,
        'expires_at': 0,
      };

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    calls.add('${request.method} $path');
    if (path == '/version') {
      return _json({
        'name': 'slimm',
        'version': '1.0.0',
        'protocol': 1,
        'capabilities': ['upload_sessions'],
      });
    }
    if (request.method == 'POST' && path == '/attachments') {
      final status = singleStatus;
      if (status != null) return http.Response('error code: $status', status);
      return _json(_attachment('single', request.bodyBytes.length), 201);
    }
    if (request.method == 'POST' && path == '/attachments/uploads') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final id = body['id'] as String?;
      createIds.add(id);
      final key = id ?? 'server-${_creates + 1}';
      sessions.putIfAbsent(key, () => []);
      sizes[key] = body['size'] as int;
      if (loseCreateAnswer(++_creates)) {
        throw http.ClientException('connection reset');
      }
      return _json(_session(key), 201);
    }
    final id = path.split('/')[3];
    if (!sessions.containsKey(id)) return _json({'error': 'not found'}, 404);
    if (request.method == 'GET') return _json(_session(id));
    if (request.method == 'DELETE') {
      sessions.remove(id);
      return http.Response('', 204);
    }
    if (request.method == 'PUT') {
      final keep = cutPut(++_puts);
      final bytes = request.bodyBytes;
      sessions[id]!.addAll(keep == null ? bytes : bytes.take(keep));
      return keep == null
          ? _json(_session(id))
          : _json({'error': 'cut', 'code': 'upload_cut'}, putStatus);
    }
    return _json(_attachment('session', sessions[id]!.length), 201);
  }

  Map<String, dynamic> _attachment(String id, int size) => {
        'id': id,
        'filename': 'a.bin',
        'content_type': 'application/octet-stream',
        'size': size,
      };
}

SlimmApi _api(_Server server) => SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u',
          accessToken: 'access',
          refreshToken: 'refresh',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient(server.handle),
    );

Uint8List _bytes(int n) =>
    Uint8List.fromList(List.generate(n, (i) => (i * 7 + 3) & 0xff));

Future<Attachment> _upload(
  SlimmApi api,
  Uint8List data, {
  int sessionThreshold = 0,
  List<String>? capabilities = const ['upload_sessions'],
  void Function(int)? onProgress,
  void Function(int)? onSending,
  void Function(bool)? onRetrying,
  UploadCancelToken? cancel,
}) =>
    api.uploadAttachmentAuto(
      UploadSource(
        open: () => Stream.fromIterable([
          for (var i = 0; i < data.length; i += 10)
            data.sublist(i, i + 10 > data.length ? data.length : i + 10),
        ]),
      ),
      length: data.length,
      capabilities: capabilities,
      sessionThreshold: sessionThreshold,
      partBytes: 30,
      onProgress: onProgress,
      onSending: onSending,
      onRetrying: onRetrying,
      cancel: cancel,
      backoff: (_) => const Duration(milliseconds: 5),
      stallLimit: const Duration(milliseconds: 200),
    );

void main() {
  group('creating a session', () {
    test(
        'every retry of a create carries the same client id, so the server '
        'opens one session', () async {
      final server = _Server()..loseCreateAnswer = (attempt) => attempt == 1;
      final attachment = await _upload(_api(server), _bytes(100));

      expect(attachment.id, 'session');
      expect(server.createIds, hasLength(2));
      expect(server.createIds.first, isNotNull);
      expect(server.createIds.toSet(), hasLength(1), reason: 'one id, retried');
      expect(server.sizes, hasLength(1), reason: 'one session was opened');
    });

    test('a create given up on is discarded, so it holds no cap', () async {
      final server = _Server()..loseCreateAnswer = (_) => true;

      await expectLater(
        _upload(_api(server), _bytes(100)),
        throwsA(isA<TransportException>()),
      );
      await pumpEventQueue();

      final id = server.createIds.first;
      expect(server.calls, contains('DELETE /attachments/uploads/$id'));
      expect(server.sessions, isEmpty);
    });

    test('a create cancelled while in flight is discarded', () async {
      final server = _Server();
      final cancel = UploadCancelToken();
      server.loseCreateAnswer = (_) {
        cancel.cancel();
        return true;
      };

      await expectLater(
        _upload(_api(server), _bytes(100), cancel: cancel),
        throwsA(isA<UploadCancelled>()),
      );
      await pumpEventQueue();

      expect(server.sessions, isEmpty);
    });
  });

  test('a part the server answers 408 for resumes from what it kept', () async {
    final server = _Server()..cutPut = (put) => put == 2 ? 12 : null;
    final data = _bytes(100);
    final progress = <int>[];
    final sending = <int>[];

    final attachment = await _upload(_api(server), data,
        onProgress: progress.add, onSending: sending.add);

    expect(attachment.id, 'session');
    final cutAt = sending.indexOf(60);
    expect(cutAt, isNot(-1), reason: 'the whole second part went out');
    expect(sending.indexOf(42), greaterThan(cutAt),
        reason: 'after the cut the bar goes back to the 42 bytes held');
    expect(progress, isNot(contains(60)), reason: 'the server never held 60');
    expect(progress, containsAllInOrder([30, 42, 100]));
  });

  group('one request or a session', () {
    // 502 and 504 from a proxy, 499 from Traefik's own read timeout, 408 from the server.
    for (final status in [502, 504, 499, 408]) {
      test('a single request cut with a $status is sent again as a session',
          () async {
        final server = _Server()..singleStatus = status;
        final retrying = <bool>[];
        final progress = <int>[];

        final attachment = await _upload(
          _api(server),
          _bytes(100),
          sessionThreshold: 1 << 20,
          capabilities: null,
          onRetrying: retrying.add,
          onProgress: progress.add,
        );

        expect(attachment.id, 'session');
        expect(server.calls.first, 'POST /attachments');
        expect(server.calls, contains('POST /attachments/uploads'));
        expect(retrying, [true, false]);
        expect(progress.last, 100);
      });
    }

    test('a refusal no session could fix is not retried as one', () async {
      final server = _Server()..singleStatus = 413;

      await expectLater(
        _upload(_api(server), _bytes(100), sessionThreshold: 1 << 20),
        throwsA(isA<ServerException>()),
      );
      expect(server.calls, ['POST /attachments']);
    });

    test('a slow measured link sends a mid-size file in parts', () async {
      final server = _Server();
      final api = _api(server);
      api.link.uplink.record(256 * 1024, const Duration(seconds: 10));
      final data = _bytes(600 * 1024);

      await api.uploadAttachmentAuto(
        UploadSource(open: () => Stream.value(data)),
        length: data.length,
        capabilities: const ['upload_sessions'],
      );

      expect(server.calls.first, 'POST /attachments/uploads');
    });

    test('limits follow the measured speed between the floor and 4 MiB', () {
      expect(singleRequestLimit(bytesPerSecond: null), 1024 * 1024);
      expect(singleRequestLimit(bytesPerSecond: 37000), 740000);
      expect(singleRequestLimit(bytesPerSecond: 1e9), kSingleRequestMax);
      expect(singleRequestLimit(bytesPerSecond: 10), kUploadSessionFloor);
    });

    test('the estimate ignores tiny samples and forgets an old link', () {
      var clock = DateTime(2026, 12, 5);
      final estimate = UplinkEstimate(now: () => clock);
      estimate.record(1000, const Duration(milliseconds: 1));
      expect(estimate.bytesPerSecond, isNull, reason: 'mostly latency');
      estimate.record(1 << 20, const Duration(seconds: 1));
      expect(estimate.bytesPerSecond, 1 << 20);
      clock = clock.add(const Duration(minutes: 11));
      expect(estimate.bytesPerSecond, isNull);
    });
  });
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A run that quits or crashes mid-upload leaves its session on the server;
/// the ledger lets the next run discard it, so it stops holding a slot.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

/// What the app's preferences hold between runs.
class _Kept implements UploadSessionStore {
  List<String> ids = [];

  @override
  Future<List<String>> read() async => ids;

  @override
  Future<void> write(List<String> ids) async => this.ids = List.of(ids);
}

class _Server {
  final held = <String, int>{};
  final sizes = <String, int>{};
  final calls = <String>[];

  /// While set, every PUT waits on it, as a run that is still sending does.
  Completer<void>? holdPuts;

  /// What a DELETE answers.
  int deleteStatus = 204;

  /// What a PUT answers when not 200, as a link that keeps failing does.
  int? putStatus;

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json'});

  Map<String, dynamic> _session(String id) => {
        'id': id,
        'size': sizes[id],
        'offset': held[id],
        'part_max_bytes': 1 << 24,
        'expires_at': 0,
      };

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    calls.add('${request.method} $path');
    if (request.method == 'POST' && path == '/attachments/uploads') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final id = body['id'] as String;
      sizes[id] = body['size'] as int;
      held[id] = 0;
      return _json(_session(id), 201);
    }
    final id = path.split('/')[3];
    if (request.method == 'DELETE') {
      if (deleteStatus != 204) return _json({'error': 'busy'}, deleteStatus);
      return held.remove(id) == null
          ? _json({'error': 'upload not found'}, 404)
          : http.Response('', 204);
    }
    if (!held.containsKey(id)) return _json({'error': 'not found'}, 404);
    if (request.method == 'GET') return _json(_session(id));
    if (request.method == 'PUT') {
      await holdPuts?.future;
      if (!held.containsKey(id)) return _json({'error': 'not found'}, 404);
      if (putStatus case final status?) return _json({'error': 'x'}, status);
      held[id] = held[id]! + request.bodyBytes.length;
      return _json(_session(id));
    }
    held.remove(id);
    return _json({
      'id': 'done',
      'filename': 'a.bin',
      'content_type': 'application/octet-stream',
      'size': sizes[id],
    }, 201);
  }
}

SlimmApi _run(_Server server, _Kept kept) {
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
    httpClient: MockClient(server.handle),
  );
  api.link.uploadLedger.persistIn(kept);
  return api;
}

Future<Attachment> _upload(SlimmApi api, {String? resumeKey}) {
  final data = Uint8List(300 * 1000);
  return api.uploadAttachmentAuto(
    UploadSource(open: () => Stream.value(data)),
    length: data.length,
    capabilities: const ['upload_sessions'],
    resumeKey: resumeKey,
    backoff: (_) => const Duration(milliseconds: 5),
    stallLimit: const Duration(milliseconds: 100),
  );
}

void main() {
  test('a session a run left open is discarded by the next run', () async {
    final server = _Server()..holdPuts = Completer<void>();
    final kept = _Kept();
    unawaited(_upload(_run(server, kept)));
    await pumpEventQueue();
    expect(kept.ids, hasLength(1), reason: 'noted before its create went out');
    final id = kept.ids.single;

    await _run(server, kept).discardLeftoverUploads();
    await pumpEventQueue();

    expect(server.calls, contains('DELETE /attachments/uploads/$id'));
    expect(server.held, isEmpty);
    expect(kept.ids, isEmpty);
  });

  test('a finished upload leaves nothing for the next run', () async {
    final kept = _Kept();
    await _upload(_run(_Server(), kept));
    await pumpEventQueue();
    expect(kept.ids, isEmpty);
  });

  test('a run never discards the sessions it is still sending', () async {
    final server = _Server()..holdPuts = Completer<void>();
    final api = _run(server, _Kept());
    unawaited(_upload(api));
    await pumpEventQueue();

    await api.discardLeftoverUploads();

    expect(server.calls.where((call) => call.startsWith('DELETE')), isEmpty);
  });

  test('a server it cannot reach now keeps the leftovers for a later run',
      () async {
    final server = _Server()..holdPuts = Completer<void>();
    final kept = _Kept();
    unawaited(_upload(_run(server, kept)));
    await pumpEventQueue();
    server.deleteStatus = 503;

    await _run(server, kept).discardLeftoverUploads();
    await pumpEventQueue();

    expect(kept.ids, hasLength(1));
  });

  test('a session the server has dropped on its own is forgotten unasked',
      () async {
    final server = _Server();
    final twoDaysAgo = DateTime.now().subtract(const Duration(days: 2));
    final kept = _Kept()
      ..ids = [uuidV7At(twoDaysAgo.millisecondsSinceEpoch, Random(1))];

    await _run(server, kept).discardLeftoverUploads();

    expect(server.calls, isEmpty);
  });

  test('a session kept for a retry stays noted until the file is removed',
      () async {
    final server = _Server()..putStatus = 503;
    final kept = _Kept();
    final api = _run(server, kept);
    await expectLater(
        _upload(api, resumeKey: 'f1'), throwsA(isA<ApiException>()));
    await pumpEventQueue();
    expect(kept.ids, hasLength(1));

    api.abandonUpload('f1');
    await pumpEventQueue();

    expect(kept.ids, isEmpty);
  });

  test('discarding the open uploads asks the server for each one now',
      () async {
    final server = _Server()..holdPuts = Completer<void>();
    final kept = _Kept();
    final api = _run(server, kept);
    unawaited(_upload(api));
    await pumpEventQueue();
    final id = kept.ids.single;

    await api.discardOpenUploads();
    await pumpEventQueue();

    expect(server.calls, contains('DELETE /attachments/uploads/$id'));
    expect(server.held, isEmpty);
    expect(kept.ids, isEmpty);
  });

  test('an upload the sign-out discarded does not open a new session',
      () async {
    final server = _Server()..holdPuts = Completer<void>();
    final api = _run(server, _Kept());
    final upload = expectLater(_upload(api), throwsA(isA<UploadCancelled>()));
    await pumpEventQueue();

    await api.discardOpenUploads();
    server.holdPuts!.complete();
    await upload;

    expect(
      server.calls.where((c) => c == 'POST /attachments/uploads'),
      hasLength(1),
    );
    expect(server.held, isEmpty);
  });

  test('an upload still queued at sign-out opens no session of its own',
      () async {
    final server = _Server()..holdPuts = Completer<void>();
    final api = _run(server, _Kept());
    final uploads = [
      for (var i = 0; i < 4; i++)
        expectLater(_upload(api), throwsA(isA<UploadCancelled>())),
    ];
    await pumpEventQueue();
    int creates() =>
        server.calls.where((c) => c == 'POST /attachments/uploads').length;
    expect(creates(), 3, reason: 'the fourth waits for one of three slots');

    await api.discardOpenUploads();
    server.holdPuts!.complete();
    await Future.wait(uploads);

    expect(creates(), 3);
    expect(server.held, isEmpty);
  });

  test('discarding the open uploads gives up on a server that never answers',
      () async {
    final server = _Server()..holdPuts = Completer<void>();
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
      httpClient: MockClient((request) async {
        if (request.method == 'DELETE') {
          await Completer<void>().future;
        }
        return server.handle(request);
      }),
    );
    unawaited(_upload(api));
    await pumpEventQueue();

    await api.discardOpenUploads(timeout: const Duration(milliseconds: 50));
  });

  test(
      'a file that can no longer be read fails at once, not after a retry hunt',
      () async {
    final server = _Server();
    final api = _run(server, _Kept());
    final data = Uint8List(300 * 1000);

    final started = DateTime.now();
    await expectLater(
      api.uploadAttachmentAuto(
        UploadSource(
          open: () async* {
            yield data.sublist(0, 1000);
            throw StateError('the file was removed');
          },
        ),
        length: data.length,
        capabilities: const ['upload_sessions'],
        backoff: (_) => const Duration(milliseconds: 5),
        stallLimit: const Duration(seconds: 5),
      ),
      throwsA(isA<UnreadableFileException>()),
    );

    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 2)),
    );
  });

  test('a kept session is discarded when its retry is cancelled while waiting',
      () async {
    final server = _Server()..putStatus = 503;
    final cancel = UploadCancelToken();
    var lookups = 0;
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
      httpClient: MockClient((request) async {
        final lookup = request.method == 'GET' &&
            request.url.path.startsWith('/attachments/uploads/');
        if (lookup && server.putStatus == null) {
          lookups++;
          cancel.cancel();
          return http.Response('{}', 503);
        }
        return server.handle(request);
      }),
    );
    await expectLater(
        _upload(api, resumeKey: 'f1'), throwsA(isA<ApiException>()));
    final id = server.held.keys.single;
    server.putStatus = null;

    final data = Uint8List(300 * 1000);
    await expectLater(
      api.uploadAttachmentAuto(
        UploadSource(open: () => Stream.value(data)),
        length: data.length,
        capabilities: const ['upload_sessions'],
        resumeKey: 'f1',
        cancel: cancel,
        backoff: (_) => const Duration(milliseconds: 5),
      ),
      throwsA(isA<UploadCancelled>()),
    );
    await pumpEventQueue();

    expect(lookups, greaterThan(0));
    expect(server.calls, contains('DELETE /attachments/uploads/$id'));
  });
}

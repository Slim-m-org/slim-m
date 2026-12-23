// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which way a file goes on a shared, slow or stalling link, and what the
/// caller is told meanwhile: files picked together share the link, a file sent
/// as one part resumes where a cut left it, progress never runs ahead of the
/// server, a wait for a session slot reads as queued, and a voice message
/// rides a session when the server keeps its mark.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

const _kb = 1000;

/// A server that keys sessions by the client's id and keeps what each part
/// delivered, as the real one does.
class _Server {
  final sizes = <String, int>{};
  final held = <String, int>{};
  final creates = <Map<String, dynamic>>[];
  final puts = <({String id, int offset, int length})>[];
  final calls = <String>[];

  /// Kept bytes for the 1-based PUT, which then answers 502 as a proxy's cut.
  int? Function(int put) cutPut = (_) => null;

  /// While set, every PUT waits on it, the way a part on a slow link does.
  Completer<void>? holdPuts;

  /// Whether a create answers the voice mark back, as a server that keeps it does.
  bool keepsVoice = true;

  /// The status every POST /attachments answers, or null to store it.
  int? singleStatus;

  /// The query of each POST /attachments.
  final singles = <Map<String, String>>[];

  var _puts = 0;

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json'});

  Map<String, dynamic> _session(String id, {bool voice = false}) => {
        'id': id,
        'size': sizes[id],
        'offset': held[id],
        'part_max_bytes': 1 << 24,
        'expires_at': 0,
        if (voice) 'voice': true,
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
      singles.add(request.url.queryParameters);
      final status = singleStatus;
      if (status != null) return http.Response('error code: $status', status);
      return _json(_attachment('single', request.bodyBytes.length), 201);
    }
    if (request.method == 'POST' && path == '/attachments/uploads') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      creates.add(body);
      final id = body['id'] as String;
      sizes[id] = body['size'] as int;
      held.putIfAbsent(id, () => 0);
      return _json(
          _session(id, voice: keepsVoice && body['voice'] == true), 201);
    }
    final id = path.split('/')[3];
    if (!held.containsKey(id)) return _json({'error': 'not found'}, 404);
    if (request.method == 'GET') return _json(_session(id));
    if (request.method == 'DELETE') {
      held.remove(id);
      return http.Response('', 204);
    }
    if (request.method == 'PUT') {
      await holdPuts?.future;
      final bytes = request.bodyBytes;
      final offset = int.parse(request.url.queryParameters['offset']!);
      puts.add((id: id, offset: offset, length: bytes.length));
      final keep = cutPut(++_puts);
      held[id] = held[id]! + (keep ?? bytes.length);
      return keep == null
          ? _json(_session(id))
          : http.Response('error code: 502', 502);
    }
    return _json(_attachment(id, held[id]!), 201);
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
  int length, {
  VoiceInfo? voice,
  void Function(int)? onProgress,
  void Function(int)? onSending,
  void Function(bool)? onQueued,
}) {
  final data = _bytes(length);
  return api.uploadAttachmentAuto(
    UploadSource(open: () => Stream.value(data)),
    length: length,
    capabilities: const ['upload_sessions'],
    voice: voice,
    onProgress: onProgress,
    onSending: onSending,
    onQueued: onQueued,
    backoff: (_) => const Duration(milliseconds: 5),
    stallLimit: const Duration(seconds: 2),
  );
}

/// The first part each session sent: the whole file, or less.
Iterable<int> _firstParts(_Server server) => server.creates.map((create) {
      final id = create['id'] as String;
      return server.puts.firstWhere((put) => put.id == id).length;
    });

void main() {
  group('files picked together share the link', () {
    for (final measured in [true, false]) {
      final link = measured ? 'a 50 KB/s link' : 'a link not yet measured';
      test(
          'on $link no 900 KB file goes as a plain request, and at most '
          'one as a single part', () async {
        final server = _Server();
        final api = _api(server);
        if (measured) {
          api.link.uplink.record(500 * _kb, const Duration(seconds: 10));
        }

        await Future.wait(
            [for (var i = 0; i < 4; i++) _upload(api, 900 * _kb)]);

        expect(server.calls, isNot(contains('POST /attachments')));
        expect(server.creates, hasLength(4));
        expect(_firstParts(server).where((part) => part == 900 * _kb).length,
            lessThanOrEqualTo(1));
      });
    }

    test('a file the link carries in a few seconds still goes as one request',
        () async {
      final server = _Server();
      final api = _api(server);
      api.link.uplink.record(1000 * _kb, const Duration(seconds: 1));

      await _upload(api, 900 * _kb);

      expect(server.calls, ['POST /attachments']);
    });
  });

  test(
      'a file sent as one part that a proxy cuts carries on from what the '
      'server kept', () async {
    final server = _Server()..cutPut = (put) => put == 1 ? 400 * _kb : null;
    final api = _api(server);
    api.link.uplink.record(1000 * _kb, const Duration(seconds: 10));

    await _upload(api, 1000 * _kb);

    expect(server.calls, isNot(contains('POST /attachments')));
    expect(server.puts.first.offset, 0);
    expect(server.puts.first.length, 1000 * _kb, reason: 'the whole file');
    expect(server.puts[1].offset, 400 * _kb, reason: 'not sent again from 0');
  });

  test('progress never claims bytes the server does not hold yet', () async {
    final server = _Server();
    final api = _api(server);
    final overclaims = <int>[];
    final ahead = <int>[];
    String? id;
    int heldNow() =>
        server.held[id ??= server.creates.single['id'] as String] ?? 0;

    await _upload(
      api,
      2000 * _kb,
      onProgress: (sent) {
        if (sent > heldNow()) overclaims.add(sent);
      },
      onSending: (sending) {
        if (sending > heldNow()) ahead.add(sending);
      },
    );

    expect(overclaims, isEmpty);
    expect(ahead, isNotEmpty, reason: 'a part in flight still shows moving');
  });

  test(
      'a cut plain request waiting for a session slot says it is queued, '
      'and goes before files that were waiting', () async {
    final server = _Server()..holdPuts = Completer<void>();
    final api = _api(server);
    final busy = [for (var i = 0; i < 3; i++) _upload(api, 300 * _kb + i)];
    await pumpEventQueue();
    final laterQueued = <bool>[];
    final later = _upload(api, 400 * _kb, onQueued: laterQueued.add);
    await pumpEventQueue();
    expect(laterQueued, [true]);

    server.singleStatus = 502;
    final cutQueued = <bool>[];
    final cut = _upload(api, 50 * _kb, onQueued: cutQueued.add);
    await pumpEventQueue(times: 50);
    expect(cutQueued, [true],
        reason: 'it lost its request and waits for a slot');

    server.holdPuts!.complete();
    await Future.wait([...busy, later, cut]);

    final sizes = server.creates.map((create) => create['size']).toList();
    expect(sizes.indexOf(50 * _kb), lessThan(sizes.indexOf(400 * _kb)));
    expect(cutQueued, [true, false]);
    expect(laterQueued, [true, false]);
  });

  group('a voice message', () {
    final voice = VoiceInfo(
      duration: const Duration(milliseconds: 4200),
      waveform: List.generate(VoiceInfo.buckets, (i) => i),
    );

    test('goes in a session that carries its mark', () async {
      final server = _Server();

      await _upload(_api(server), 300 * _kb, voice: voice);

      expect(server.calls, isNot(contains('POST /attachments')));
      final create = server.creates.single;
      expect(create['voice'], true);
      expect(create['duration_ms'], 4200);
      expect(create['waveform'], hasLength(VoiceInfo.buckets));
    });

    test('does not wait behind three large files for a session slot', () async {
      final server = _Server()..holdPuts = Completer<void>();
      final api = _api(server);
      final busy = [for (var i = 0; i < 3; i++) _upload(api, 300 * _kb + i)];
      await pumpEventQueue();
      final queued = <bool>[];

      final clip =
          _upload(api, 300 * _kb + 9, voice: voice, onQueued: queued.add);
      await pumpEventQueue();

      expect(queued, isEmpty, reason: 'it took no slot, so it never queued');
      expect(server.creates, hasLength(4),
          reason: 'its session opened at once');
      server.holdPuts!.complete();
      await Future.wait([...busy, clip]);
    });

    test('goes as one marked request to a server that ignores the mark',
        () async {
      final server = _Server()..keepsVoice = false;

      final attachment = await _upload(_api(server), 300 * _kb, voice: voice);
      await pumpEventQueue();

      expect(attachment.id, 'single');
      final id = server.creates.single['id'];
      expect(server.calls, contains('DELETE /attachments/uploads/$id'));
      expect(server.singles.single['voice'], 'true');
      expect(server.singles.single['duration_ms'], '4200');
    });
  });
}

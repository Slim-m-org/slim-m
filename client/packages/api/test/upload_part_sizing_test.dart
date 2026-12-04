// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Part sizing over a simulated link: a fake clock the fake proxy advances.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

const _mb = 1024 * 1024;

/// A server behind a proxy that cuts any PUT taking over [proxyTimeout].
class _SlowLink {
  _SlowLink({required this.bytesPerSecond});

  final int bytesPerSecond;
  static const proxyTimeout = 60;
  var clock = DateTime(2026);
  var held = 0;
  final partSizes = <int>[];
  var cuts = 0;
  late final int size;

  http.Response _json(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );

  Map<String, dynamic> get _session => {
        'id': 'up1',
        'size': size,
        'offset': held,
        'part_max_bytes': 16 * _mb,
        'expires_at': 0,
      };

  Future<http.Response> handle(http.Request r) async {
    final path = r.url.path;
    if (r.method == 'POST' && path == '/attachments/uploads') {
      size = (jsonDecode(r.body) as Map<String, dynamic>)['size'] as int;
      return _json(_session, 201);
    }
    if (r.method == 'GET') return _json(_session);
    if (r.method == 'POST') {
      return _json({
        'id': 'att1',
        'filename': 'f.jpg',
        'content_type': 'image/jpeg',
        'size': size,
      }, 201);
    }
    final body = r.bodyBytes.length;
    partSizes.add(body);
    final seconds = body / bytesPerSecond;
    if (seconds > proxyTimeout) {
      cuts++;
      clock = clock.add(const Duration(seconds: proxyTimeout));
      held += proxyTimeout * bytesPerSecond;
      return _json({'error': 'bad gateway'}, 502);
    }
    clock = clock.add(Duration(milliseconds: (seconds * 1000).round()));
    held += body;
    return _json(_session);
  }
}

Future<Attachment> _upload(_SlowLink link, int length) {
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
    httpClient: MockClient(link.handle),
  );
  return api.uploadAttachmentAuto(
    UploadSource(open: () => Stream.value(Uint8List(length))),
    length: length,
    capabilities: const ['upload_sessions'],
    filename: 'f.jpg',
    backoff: (_) => Duration.zero,
    now: () => link.clock,
  );
}

void main() {
  test('a slow link gets parts that finish in about 15 seconds', () async {
    final link = _SlowLink(bytesPerSecond: 25 * 1024);
    await _upload(link, 14 * _mb);
    expect(link.cuts, 0);
    expect(link.held, 14 * _mb);
    // Settled parts take 15 s at 25 KB/s, never close to the proxy's 60 s.
    expect(link.partSizes.skip(2).take(5), everyElement(lessThan(500 * 1024)));
    expect(link.partSizes.reduce((a, b) => a > b ? a : b), lessThan(_mb));
  });

  test('a link slower than the first probe is cut, then resumes smaller',
      () async {
    final link = _SlowLink(bytesPerSecond: 6 * 1024);
    final attachment = await _upload(link, 5 * _mb);
    expect(attachment.id, 'att1');
    expect(link.held, 5 * _mb);
    expect(link.cuts, greaterThan(0));
    // After the 502 the next part is smaller than the one that was cut.
    expect(link.partSizes[1], lessThan(link.partSizes[0]));
    expect(link.partSizes.skip(1), everyElement(lessThan(512 * 1024)));
  });

  test('a fast link ramps to full parts within a few requests', () async {
    final link = _SlowLink(bytesPerSecond: 50 * _mb);
    await _upload(link, 100 * _mb);
    expect(link.cuts, 0);
    expect(link.partSizes.take(3), [512 * 1024, 2 * _mb, 8 * _mb]);
    expect(link.partSizes.skip(3).take(4), everyElement(16 * _mb));
    expect(link.partSizes.length, lessThan(12));
  });
}

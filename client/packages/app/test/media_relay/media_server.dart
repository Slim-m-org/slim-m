// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A loopback media server and the clip it serves, for the relay suites.
///
/// Not a `_test.dart` file, so `flutter test` does not try to run it.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

const _certificates = '../api/test/fixtures/direct_route';

/// Trusts only the test certificate authority.
SecurityContext trustingTestAuthority() =>
    SecurityContext()..setTrustedCertificates('$_certificates/ca.pem');

/// [seconds] of silence as 16-bit mono at 8 kHz.
Uint8List silentWav({int seconds = 120}) {
  const rate = 8000;
  final size = rate * seconds * 2;
  final data = ByteData(44 + size);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      data.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  data.setUint32(4, 36 + size, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  data.setUint32(40, size, Endian.little);
  return data.buffer.asUint8List();
}

typedef SeenRequest = ({String path, String? range, String? authorization});

/// Serves one body with byte ranges, or whatever [answer] says instead.
class MediaServer {
  MediaServer._(this._server);

  final HttpServer _server;
  final seen = <SeenRequest>[];

  int get port => _server.port;

  /// With [certificate], a fixture's name, the server speaks TLS as that host.
  static Future<MediaServer> start({
    List<int> body = const [],
    String? certificate,
    void Function(HttpRequest request)? answer,
  }) async {
    final address = InternetAddress.loopbackIPv4;
    final server = MediaServer._(
      certificate == null
          ? await HttpServer.bind(address, 0)
          : await HttpServer.bindSecure(
              address,
              0,
              SecurityContext()
                ..useCertificateChain('$_certificates/$certificate.pem')
                ..usePrivateKey('$_certificates/$certificate.key'),
            ),
    );
    addTearDown(() => server._server.close(force: true));
    server._server.listen((request) {
      server.seen.add((
        path: request.uri.path,
        range: request.headers.value('range'),
        authorization: request.headers.value('authorization'),
      ));
      if (answer != null) return answer(request);
      _serve(request, body);
    }, onError: (Object _) {});
    return server;
  }

  static void _serve(HttpRequest request, List<int> body) {
    final response = request.response;
    final range = RegExp(
      r'bytes=(\d+)-',
    ).firstMatch(request.headers.value('range') ?? '');
    final from = range == null ? 0 : int.parse(range.group(1)!);
    response.headers
      ..set('accept-ranges', 'bytes')
      ..contentType = ContentType('video', 'mp4');
    if (range != null) {
      response.statusCode = 206;
      response.headers.set(
        'content-range',
        'bytes $from-${body.length - 1}/${body.length}',
      );
    }
    response.contentLength = body.length - from;
    response.add(body.sublist(from));
    response.close().catchError((_) {});
  }
}

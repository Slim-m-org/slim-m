// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The relay on its own: who it answers, and what it does when either end of
/// a read goes away.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/media_relay/local_media_relay.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

/// One upstream answer whose body the test feeds by hand.
class _Upstream {
  _Upstream({this.length});

  final int? length;
  bool cancelled = false;
  bool paused = false;
  late final body = StreamController<List<int>>(
    onCancel: () => cancelled = true,
    onPause: () => paused = true,
    onResume: () => paused = false,
  );

  api.AttachmentDownload get answer => api.AttachmentDownload(
    body: body.stream,
    contentType: 'video/mp4',
    contentLength: length,
  );
}

Future<LocalMediaRelay> _relay(RelayFetch fetch) async {
  final relay = await LocalMediaRelay.open(fetch);
  addTearDown(relay.close);
  return relay;
}

Future<HttpClientResponse> _get(Uri uri, {String? range}) async {
  final client = HttpClient();
  addTearDown(() => client.close(force: true));
  final request = await client.getUrl(uri);
  if (range != null) request.headers.set('range', range);
  return request.close();
}

api.AttachmentDownload _bytes(List<int> bytes) => api.AttachmentDownload(
  body: Stream.value(bytes),
  contentType: 'video/mp4',
  contentLength: bytes.length,
);

void main() {
  test('answers only its own address, on loopback', () async {
    final asked = <String?>[];
    final relay = await _relay((range) async {
      asked.add(range);
      return _bytes([1, 2, 3]);
    });
    expect(relay.uri.host, '127.0.0.1');
    expect(relay.uri.path.length, greaterThan(40));

    final wrong = await _get(relay.uri.replace(path: '/'));
    expect(wrong.statusCode, 404);
    expect(asked, ['bytes=0-']);
  });

  test('the answer fetched on open serves the first read; later ranges are '
      'passed on', () async {
    final asked = <String?>[];
    final relay = await _relay((range) async {
      asked.add(range);
      return _bytes([1, 2, 3]);
    });
    await (await _get(relay.uri, range: 'bytes=0-')).drain<void>();
    expect(asked, ['bytes=0-']);
    await (await _get(relay.uri, range: 'bytes=2-')).drain<void>();
    expect(asked, ['bytes=0-', 'bytes=2-']);
  });

  test('a reader that leaves ends the upstream read', () async {
    final upstream = _Upstream();
    final relay = await _relay((_) async => upstream.answer);
    final socket = await Socket.connect(relay.uri.host, relay.uri.port);
    socket.write(
      'GET ${relay.uri.path} HTTP/1.1\r\nhost: x\r\nrange: bytes=0-\r\n\r\n',
    );
    upstream.body.add(List.filled(1024, 0));
    await socket.first;
    socket.destroy();
    await pollUntil(() {
      if (!upstream.cancelled) upstream.body.add(List.filled(1024, 0));
      return upstream.cancelled;
    }, reason: 'the upstream read outlived its reader');
  });

  test('a reader that stops reading pauses the upstream read, and leaving '
      'then still ends it', () async {
    final upstream = _Upstream();
    final relay = await _relay((_) async => upstream.answer);
    final socket = await Socket.connect(relay.uri.host, relay.uri.port);
    final reading = socket.listen((_) {})..pause();
    socket.write(
      'GET ${relay.uri.path} HTTP/1.1\r\nhost: x\r\nrange: bytes=0-\r\n\r\n',
    );
    await pollUntil(() {
      if (!upstream.paused) upstream.body.add(List.filled(1 << 20, 0));
      return upstream.paused;
    }, reason: 'the relay took everything without a reader');
    unawaited(reading.cancel());
    socket.destroy();
    await pollUntil(
      () => upstream.cancelled,
      reason: 'a paused read outlived its reader',
    );
  });

  for (final length in [null, 100]) {
    test(
      'a read that breaks off does not look finished (length $length)',
      () async {
        final upstream = _Upstream(length: length);
        final relay = await _relay((_) async => upstream.answer);
        upstream.body.add([1, 2, 3]);
        final response = await _get(relay.uri, range: 'bytes=0-');
        final received = response.drain<void>();
        upstream.body.addError(const SocketException('gone'));
        await expectLater(received, throwsA(isA<Exception>()));
      },
    );
  }

  test('a source that fails later answers with an error status', () async {
    var asked = 0;
    final relay = await _relay((_) async {
      if (asked++ > 0) throw const api.UnauthorizedException('no');
      return _bytes([1]);
    });
    expect((await _get(relay.uri, range: 'bytes=5-')).statusCode, 502);
  });

  test('closing drops an answer nobody read', () async {
    final upstream = _Upstream();
    final relay = await LocalMediaRelay.open((_) async => upstream.answer);
    relay.close();
    await pollUntil(() => upstream.cancelled, reason: 'still held open');
    await expectLater(_get(relay.uri), throwsA(isA<SocketException>()));
  });

  test('closing also ends a read that was still being opened', () async {
    final upstream = _Upstream(length: 100);
    final opening = Completer<void>();
    final opened = Completer<void>();
    final relay = await _relay((range) async {
      if (range == 'bytes=0-') return _bytes([1]);
      opening.complete();
      await opened.future;
      return upstream.answer;
    });
    final reading = _get(relay.uri, range: 'bytes=5-');
    unawaited(reading.then((_) {}, onError: (_) {}));
    await opening.future;
    relay.close();
    opened.complete();
    await pollUntil(() => upstream.cancelled, reason: 'still held open');
  });

  test('comes back on the same address after losing its listener', () async {
    final relay = await _relay((_) async => _bytes([1, 2]));
    await relay.debugLoseListener();
    await expectLater(_get(relay.uri), throwsA(isA<SocketException>()));
    await relay.revive();
    expect((await _get(relay.uri)).statusCode, 200);
  });
}

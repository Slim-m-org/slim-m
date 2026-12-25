// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A video opened before the access token rotated must reopen when playback
/// starts, and every read after the rotation must carry the current token.
///
/// Like the sibling player test this needs a real libmpv, and it serves a
/// short generated WAV from a loopback server started inside the test.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/attachment_video_reopen.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_source.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_source_io.dart';
import 'package:slimm_app/src/media_relay/relay_player.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const _video = api.Attachment(
  id: 'v1',
  filename: 'clip.wav',
  contentType: 'video/mp4',
  size: 80044,
);

Uint8List _wav() {
  const rate = 8000;
  const samples = rate * 5;
  final data = ByteData(44 + samples * 2);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      data.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  data.setUint32(4, 36 + samples * 2, Endian.little);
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
  data.setUint32(40, samples * 2, Endian.little);
  return data.buffer.asUint8List();
}

api.TokenPair _tokens(String access) => api.TokenPair(
  userId: 'u',
  accessToken: access,
  refreshToken: 'r',
  accessExpiresAt: 0,
);

/// Holds every open until the test lets it go on.
class _HeldSource implements AttachmentVideoSource {
  final held = Completer<Media>();
  final asked = Completer<void>();

  @override
  Future<Media> open({
    required api.SlimmApi apiClient,
    required api.Attachment attachment,
    required void Function(double? progress) onProgress,
  }) {
    asked.complete();
    return held.future;
  }

  @override
  bool isStale(api.SlimmApi apiClient) => true;

  @override
  void cancel() {}

  @override
  void dispose() {}
}

void main() {
  setUpAll(MediaKit.ensureInitialized);

  test('playing after the token rotated reopens with the new token', () async {
    final bytes = _wav();
    final seen = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) {
      seen.add(req.headers.value('authorization') ?? '');
      req.response.headers.set('accept-ranges', 'none');
      req.response.headers.contentType = ContentType('audio', 'wav');
      req.response.headers.contentLength = bytes.length;
      req.response.add(bytes);
      req.response.close().catchError((_) {});
    });
    final session = api.SessionStore(tokens: _tokens('tokA'));
    final client = api.SlimmApi(
      baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
      session: session,
    );
    addTearDown(client.close);

    final player = createRelayPlayer();
    addTearDown(player.dispose);
    final platform = player.platform as dynamic;
    await platform.setProperty('vo', 'null');
    await platform.setProperty('ao', 'null');

    final source = createAttachmentVideoSource();
    final reopener = StaleTokenReopener(
      player: player,
      source: source,
      apiClient: client,
      attachment: _video,
      onFailure: () => fail('reopen failed'),
    )..start();
    addTearDown(reopener.dispose);

    await player.open(
      await source.open(
        apiClient: client,
        attachment: _video,
        onProgress: (_) {},
      ),
      play: false,
    );
    await pollUntil(
      () => seen.contains('Bearer tokA'),
      reason: 'requests seen: $seen',
    );
    expect(seen, contains('Bearer tokA'));

    session.set(_tokens('tokB'));
    await player.play();

    await pollUntil(
      () => seen.contains('Bearer tokB'),
      reason: 'requests seen: $seen',
    );
    expect(seen, contains('Bearer tokB'), reason: 'requests seen: $seen');
  });

  test('a seek after the token rotated, mid-playback, reopens with the new '
      'token instead of stalling on a 401 (issue 1936)', () async {
    final bytes = _wav();
    final seen = <String>[];
    var refuse = '';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) {
      final auth = req.headers.value('authorization') ?? '';
      seen.add(auth);
      final response = req.response;
      if (auth == refuse) {
        response.statusCode = 401;
        response.close().catchError((_) {});
        return;
      }
      final range = RegExp(
        r'bytes=(\d+)-',
      ).firstMatch(req.headers.value('range') ?? '');
      final from = range == null ? 0 : int.parse(range.group(1)!);
      response.headers.set('accept-ranges', 'bytes');
      response.headers.contentType = ContentType('audio', 'wav');
      if (range != null) {
        response.statusCode = 206;
        response.headers.set(
          'content-range',
          'bytes $from-${bytes.length - 1}/${bytes.length}',
        );
      }
      response.headers.contentLength = bytes.length - from;
      response.add(bytes.sublist(from));
      response.close().catchError((_) {});
    });
    final session = api.SessionStore(tokens: _tokens('tokA'));
    final client = api.SlimmApi(
      baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
      session: session,
    );
    addTearDown(client.close);

    final player = createRelayPlayer();
    addTearDown(player.dispose);
    final platform = player.platform as dynamic;
    await platform.setProperty('vo', 'null');
    await platform.setProperty('ao', 'null');
    // No read-ahead cache, so the seek has to go back to the server.
    await platform.setProperty('cache', 'no');
    await platform.setProperty('demuxer-max-bytes', '4096');

    final source = createAttachmentVideoSource();
    final reopener = StaleTokenReopener(
      player: player,
      source: source,
      apiClient: client,
      attachment: _video,
      onFailure: () => fail('reopen failed'),
    )..start();
    addTearDown(reopener.dispose);
    player.stream.error.listen((_) => reopener.reopenIfStale());

    await player.open(
      await source.open(
        apiClient: client,
        attachment: _video,
        onProgress: (_) {},
      ),
    );
    await pollUntil(
      () => player.state.playing,
      reason: 'playback never started',
    );

    refuse = 'Bearer tokA';
    session.set(_tokens('tokB'));
    await player.seek(const Duration(seconds: 4));

    await pollUntil(
      () => seen.contains('Bearer tokB'),
      reason: 'requests seen: $seen',
    );
    expect(seen, contains('Bearer tokB'), reason: 'requests seen: $seen');
  });

  test('a video closed while it reopens reports no failure', () async {
    final client = api.SlimmApi(
      baseUrl: Uri.parse('http://127.0.0.1:9'),
      session: api.SessionStore(tokens: _tokens('tokA')),
    );
    addTearDown(client.close);
    var failures = 0;
    for (final late in [true, false]) {
      final player = createRelayPlayer();
      final source = _HeldSource();
      final reopener = StaleTokenReopener(
        player: player,
        source: source,
        apiClient: client,
        attachment: _video,
        onFailure: () => failures++,
      );
      expect(reopener.reopenIfStale(), isTrue);
      await source.asked.future;
      await reopener.dispose();
      await player.dispose();
      if (late) {
        source.held.complete(Media('fd://0/relay-none'));
      } else {
        source.held.completeError(StateError('gone'));
      }
      await pumpEventQueue();
      expect(reopener.reopenIfStale(), isFalse);
    }
    expect(failures, 0);
  });
}

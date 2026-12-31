// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Video requests use the app's own HTTP client: a real libmpv plays and seeks
/// through it, with the certificate rules of every other request.
@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:media_kit/media_kit.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_api/src/direct_route_io.dart';
import 'package:slimm_app/src/api_failure.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_source.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_source_io.dart';
import 'package:slimm_app/src/features/voice/providers/same_server_get.dart';
import 'package:slimm_app/src/media_relay/local_media_relay.dart';
import 'package:slimm_app/src/media_relay/relay_player.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'media_server.dart';

const _video = api.Attachment(
  id: 'v1',
  filename: 'clip.mp4',
  contentType: 'video/mp4',
  size: 1,
);

api.SessionStore _session() => api.SessionStore(
  tokens: const api.TokenPair(
    userId: 'u',
    accessToken: 'a',
    refreshToken: 'r',
    accessExpiresAt: 0,
  ),
);

/// A client for `https://slimm.test`, which lives at [server].
api.SlimmApi _secureClient(MediaServer server, SecurityContext trusting) {
  final base = Uri.parse('https://slimm.test');
  final client = api.SlimmApi(
    baseUrl: base,
    session: _session(),
    directRoute: IoDirectRoute(
      base,
      context: trusting,
      connectPublic: (_, _) =>
          Socket.connect(InternetAddress.loopbackIPv4, server.port),
    ),
  );
  addTearDown(client.close);
  return client;
}

api.SlimmApi _plainClient(MediaServer server) {
  final client = api.SlimmApi(
    baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
    session: _session(),
  );
  addTearDown(client.close);
  return client;
}

Future<Player> _player() async {
  final player = createRelayPlayer();
  addTearDown(player.dispose);
  final platform = player.platform as dynamic;
  await platform.setProperty('vo', 'null');
  await platform.setProperty('ao', 'null');
  // A small read-ahead, so a seek has to go back to the server.
  await platform.setProperty('demuxer-max-bytes', '65536');
  await platform.setProperty('demuxer-max-back-bytes', '0');
  // By default the player reads on instead when the target fits the socket's buffer, which grows on a slow machine.
  await platform.setProperty('stream-lavf-o', 'short_seek_size=65536');
  return player;
}

Future<Media> _open(api.SlimmApi client) {
  final AttachmentVideoSource source = createAttachmentVideoSource();
  addTearDown(source.dispose);
  return source.open(apiClient: client, attachment: _video, onProgress: (_) {});
}

/// Waits far past a loaded machine's pace, and on giving up says where the player got to.
Future<void> _untilPlayer(
  Player player,
  List<String> errors,
  bool Function() condition,
  String what,
) async {
  try {
    await pollUntil(condition, timeout: const Duration(seconds: 45));
  } on TimeoutException {
    final state = player.state;
    fail(
      '$what: duration ${state.duration}, position ${state.position}, '
      'buffering ${state.buffering}, errors $errors',
    );
  }
}

Matcher get _saysItCouldNotLoad => throwsA(
  isA<api.TransportException>().having(
    (e) => describeApiFailure('load clip.mp4', e),
    'what the row says',
    contains('load clip.mp4'),
  ),
);

void main() {
  setUpAll(MediaKit.ensureInitialized);

  test('a certificate for another host is refused before a request', () async {
    final server = await MediaServer.start(
      body: silentWav(),
      certificate: 'other.test',
    );
    final client = _secureClient(server, trustingTestAuthority());

    await expectLater(_open(client), _saysItCouldNotLoad);
    expect(server.seen, isEmpty);
  });

  test('a certificate nobody vouched for is refused the same way', () async {
    final server = await MediaServer.start(
      body: silentWav(),
      certificate: 'slimm.test',
    );
    final client = _secureClient(server, SecurityContext());

    await expectLater(_open(client), _saysItCouldNotLoad);
    expect(server.seen, isEmpty);
  });

  test('a certificate from a trusted private authority plays and seeks, '
      'reading only from where it seeks to', () async {
    final body = silentWav();
    final server = await MediaServer.start(
      body: body,
      certificate: 'slimm.test',
    );
    final media = await _open(_secureClient(server, trustingTestAuthority()));
    expect(media.httpHeaders, isNull);
    expect(media.uri, startsWith('fd://0/relay-'));

    final player = await _player();
    await player.open(media);
    await pollUntil(
      () => player.state.position > Duration.zero,
      reason: 'playback never started',
    );
    expect(player.state.duration, const Duration(seconds: 120));

    await player.seek(const Duration(seconds: 100));
    await pollUntil(
      () => player.state.position > const Duration(seconds: 100),
      reason: 'playback never went on after the seek',
    );

    final starts = [
      for (final request in server.seen)
        int.parse(
          RegExp(r'bytes=(\d+)-').firstMatch(request.range!)!.group(1)!,
        ),
    ];
    expect(starts.first, 0);
    expect(starts.last, greaterThan(body.length ~/ 2));
    expect({for (final r in server.seen) r.authorization}, {'Bearer a'});
  });

  test(
    'a redirect to another host arrives there without the session',
    () async {
      final other = await MediaServer.start(body: silentWav(seconds: 1));
      final server = await MediaServer.start(
        answer: (request) => unawaited(
          request.response.redirect(
            Uri.parse('http://localhost:${other.port}/moved'),
          ),
        ),
      );

      final player = await _player();
      await player.open(await _open(_plainClient(server)));
      await pollUntil(
        () => player.state.duration > Duration.zero,
        reason: 'the redirected clip never loaded',
      );

      expect(server.seen.first.authorization, 'Bearer a');
      expect(other.seen, isNotEmpty);
      expect({for (final r in other.seen) r.authorization}, {null});
    },
  );

  for (final (name, head) in [
    ('playlist', '#EXTM3U\n#EXTINF:1,x\n'),
    ('segment list', '#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,x\n'),
    ('edit list', '# mpv EDL v0\n'),
  ]) {
    test('addresses named by a file are not read: $name', () async {
      final other = await MediaServer.start(body: silentWav(seconds: 1));
      final server = await MediaServer.start(
        body: '${head}http://localhost:${other.port}/x.ts\n'.codeUnits,
      );
      final player = await _player();
      final errors = <String>[];
      player.stream.error.listen(errors.add);
      await player.open(await _open(_plainClient(server)));
      await pollUntil(
        () => errors.isNotEmpty || other.seen.isNotEmpty,
        reason: 'the player never gave a verdict',
      );
      expect(other.seen, isEmpty);
    });
  }

  test('the player reads only the local address, and by itself', () async {
    final player = await _player();
    final mpv = player.platform as dynamic;
    expect(await mpv.getProperty('http-proxy'), 'none');
    expect(await mpv.getProperty('access-references'), 'no');
    expect(await mpv.getProperty('ytdl'), 'no');
  });

  test('direct play keeps its credential on the media server', () async {
    final other = await MediaServer.start(body: silentWav(seconds: 1));
    final server = await MediaServer.start(
      answer: (request) => unawaited(
        request.response.redirect(
          Uri.parse('http://localhost:${other.port}/moved'),
        ),
      ),
    );
    final client = IOClient();
    addTearDown(client.close);

    await expectLater(
      LocalMediaRelay.open(
        (range) => openSameServerMedia(
          client,
          Uri.parse('http://127.0.0.1:${server.port}/stream'),
          headers: {'authorization': 'j'},
          range: range,
        ),
      ),
      throwsA(isA<Exception>()),
    );
    expect(server.seen.single.authorization, 'j');
    expect(other.seen, isEmpty);
  });

  test('direct play gives up on a media server that never answers', () async {
    final server = await MediaServer.start(answer: (_) {});
    final client = IOClient();
    addTearDown(client.close);
    await expectLater(
      openSameServerMedia(
        client,
        Uri.parse('http://127.0.0.1:${server.port}/stream'),
        headers: const {},
        deadline: const Duration(milliseconds: 100),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('direct play plays through the relay', () async {
    final server = await MediaServer.start(body: silentWav());
    final client = IOClient();
    addTearDown(client.close);
    final relay = await LocalMediaRelay.open(
      (range) => openSameServerMedia(
        client,
        Uri.parse('http://127.0.0.1:${server.port}/stream'),
        headers: {'authorization': 'j'},
        range: range,
      ),
    );
    addTearDown(relay.close);

    final player = await _player();
    final errors = <String>[];
    player.stream.error.listen(errors.add);
    await player.open(
      Media(relay.playerUri, start: const Duration(seconds: 60)),
    );
    // Loading and playing apart, so a slow start says which one it was.
    await _untilPlayer(
      player,
      errors,
      () => player.state.duration > Duration.zero,
      'the clip never loaded',
    );
    await _untilPlayer(
      player,
      errors,
      () => player.state.position > const Duration(seconds: 60),
      'playback never started',
    );
    expect({for (final r in server.seen) r.authorization}, {'j'});
  });
}

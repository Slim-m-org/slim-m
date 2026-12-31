// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A video that cannot load still says "Could not play" when the error comes
/// from a real libmpv, not only from a fake player's script.
///
/// Like the reopen test this needs a real libmpv, and it answers from a
/// loopback server started inside the test.
@Timeout(Duration(minutes: 2))
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/attachment_video_playback.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_source_io.dart';
import 'package:slimm_app/src/media_relay/relay_player.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'attachment_video_fakes.dart';

/// Opens [videoAttachment] from a loopback server that answers with [answer], returning the failures it reports.
Future<List<String>> _failuresFor(void Function(HttpResponse) answer) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) => answer(request.response));
  final client = api.SlimmApi(
    baseUrl: Uri.parse('http://127.0.0.1:${server.port}'),
    session: api.SessionStore(
      tokens: const api.TokenPair(
        userId: 'u',
        accessToken: 'a',
        refreshToken: 'r',
        accessExpiresAt: 0,
      ),
    ),
  );
  addTearDown(client.close);

  final player = createRelayPlayer();
  final platform = player.platform as dynamic;
  await platform.setProperty('vo', 'null');
  await platform.setProperty('ao', 'null');
  final failures = <String>[];
  final playback = AttachmentPlayback(
    player: player,
    source: createAttachmentVideoSource(),
    apiClient: client,
    attachment: videoAttachment,
    createController: FakeVideoController.new,
    onPlaybackError: () => failures.add('Could not play'),
  );
  addTearDown(playback.release);

  await playback.openPaused(
    await playback.source.open(
      apiClient: client,
      attachment: videoAttachment,
      onProgress: (_) {},
    ),
    volume: 100,
  );
  return failures;
}

/// libmpv's own probe precedes the settle and has no bound: about 9 s was measured on a busy machine.
const _verdictWait = Duration(seconds: 90);

void main() {
  setUpAll(MediaKit.ensureInitialized);

  test(
    'a link that dies while it plays is reported once the player settles',
    () async {
      var opened = false;
      final failures = await _failuresFor((response) {
        if (opened) response.statusCode = 404;
        opened = true;
        response.close().catchError((_) {});
      });

      await pollUntil(
        () => failures.isNotEmpty,
        timeout: _verdictWait,
        reason: 'a 404 never surfaced as Could not play',
      );
      expect(failures, ['Could not play']);
    },
  );

  test(
    'a file that is not a video is reported once the player settles',
    () async {
      final random = Random(7);
      final junk = List<int>.generate(64 * 1024, (_) => random.nextInt(256));
      final failures = await _failuresFor((response) {
        response.headers.contentType = ContentType('video', 'mp4');
        response.headers.contentLength = junk.length;
        response.add(junk);
        response.close().catchError((_) {});
      });

      await pollUntil(
        () => failures.isNotEmpty,
        timeout: _verdictWait,
        reason: 'an unreadable file never surfaced as Could not play',
      );
      expect(failures, ['Could not play']);
    },
  );
}

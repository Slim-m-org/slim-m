// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a real libmpv says about a clip filmed on a turned phone: it is
/// upright, and it is at the asked volume before it has played anything.
///
/// The fixture is 160x90 as stored, with the quarter turn a phone writes
/// beside it, two seconds long and with a tone in it.
@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/attachment_video_playback.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_source_io.dart';
import 'package:slimm_app/src/media_relay/relay_player.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'attachment_video_fakes.dart';

void main() {
  setUpAll(MediaKit.ensureInitialized);

  test('a turned clip is upright, and quiet from its first moment', () async {
    final clip = File('test/fixtures/turned_phone_clip.mp4').readAsBytesSync();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response.headers.contentType = ContentType('video', 'mp4');
      request.response.headers.contentLength = clip.length;
      request.response.add(clip);
      request.response.close().catchError((_) {});
    });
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
    // A render context does this in the app; without one the picture is skipped.
    await platform.setProperty('vid', 'auto');
    final playback = AttachmentPlayback(
      player: player,
      source: createAttachmentVideoSource(),
      apiClient: client,
      attachment: videoAttachment,
      createController: FakeVideoController.new,
      onPlaybackError: () {},
    );
    addTearDown(playback.release);

    await playback.openPaused(
      await playback.source.open(
        apiClient: client,
        attachment: videoAttachment,
        onProgress: (_) {},
      ),
      volume: 30,
    );
    Future<double> level() async =>
        double.parse(await platform.getProperty('volume') as String);

    await pollUntil(
      () => player.state.height != null,
      timeout: const Duration(seconds: 60),
      reason: 'the player never said how large the clip is',
    );
    expect((player.state.width, player.state.height), (90, 160));
    expect(player.state.position, Duration.zero);
    expect(await level(), 30);

    await player.play();
    await pollUntil(
      () => player.state.position > Duration.zero,
      timeout: const Duration(seconds: 60),
      reason: 'the clip never played',
    );
    expect(await level(), 30);
    expect(player.state.volume, 30);
  });
}

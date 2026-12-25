// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// [DirectPlayer] over `media_kit`, the player the attachment video already
/// uses, fed the same way: through a [LocalMediaRelay], so the media server is
/// only ever spoken to by the app's own HTTP client.
library;

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../media_relay/local_media_relay.dart';
import '../../../media_relay/relay_player.dart';
import 'direct_player.dart';
import 'same_server_get.dart';

class MediaKitDirectPlayer implements DirectPlayer {
  MediaKitDirectPlayer(this._http) {
    _video = VideoController(_player);
  }

  final http.Client _http;
  final Player _player = createRelayPlayer();
  LocalMediaRelay? _relay;
  bool _disposed = false;
  late final VideoController _video;

  @override
  Duration get position => _player.state.position;

  @override
  bool get isPlaying => _player.state.playing;

  @override
  bool get isBuffering => _player.state.buffering;

  @override
  Future<void> open(
    String url,
    Map<String, String> headers,
    Duration start,
  ) async {
    final relay = await LocalMediaRelay.open(
      (range) => openSameServerMedia(
        _http,
        Uri.parse(url),
        headers: headers,
        range: range,
      ),
    );
    if (_disposed) return relay.close();
    _relay?.close();
    _relay = relay;
    await _player.open(Media(relay.uri.toString(), start: start), play: false);
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setRate(double rate) => _player.setRate(rate);

  @override
  Widget buildVideo() => Video(controller: _video, controls: null);

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _player.dispose();
    _relay?.close();
  }
}

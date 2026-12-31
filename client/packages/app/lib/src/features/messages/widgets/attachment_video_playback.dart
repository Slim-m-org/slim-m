// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One video's native playback: the player, its render context, its media
/// source and the token reopener.
///
/// The inline row and any fullscreen route showing the video each hold a
/// share, and whoever lets go last disposes it, so a row unmounting under an
/// open fullscreen route cannot kill the picture still being watched.
library;

import 'dart:async';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:slimm_api/api.dart' as api;

import 'attachment_video_reopen.dart';
import 'attachment_video_source.dart';

/// How long a player error waits for the video to load or stop stalling
/// before it counts as a failure.
const kPlaybackErrorSettle = Duration(seconds: 2);

class AttachmentPlayback {
  AttachmentPlayback({
    required this.player,
    required this.source,
    required api.SlimmApi apiClient,
    required api.Attachment attachment,
    required VideoController Function() createController,
    required void Function() onPlaybackError,
  }) : _apiClient = apiClient,
       _attachment = attachment,
       _createController = createController,
       _reopener = StaleTokenReopener(
         player: player,
         source: source,
         apiClient: apiClient,
         attachment: attachment,
         onFailure: onPlaybackError,
       ),
       _onPlaybackError = onPlaybackError {
    _errorSub = player.stream.error.listen(_onError);
    _reopener.start();
  }

  final Player player;
  final AttachmentVideoSource source;
  final api.SlimmApi _apiClient;
  final api.Attachment _attachment;
  final VideoController Function() _createController;
  final StaleTokenReopener _reopener;
  final void Function() _onPlaybackError;
  late final StreamSubscription<String> _errorSub;
  Timer? _verdict;
  String _lastError = '';
  bool _erredWhileUnplayable = false;
  int _holders = 1;

  late final VideoController controller = _createController();

  /// A paused file keeps mpv's buffering flag set until it plays, so only a playing one can stall.
  bool get _playable {
    final state = player.state;
    return state.duration > Duration.zero &&
        !(state.playing && state.buffering);
  }

  /// mpv reports a hardware decoder it falls back from as an error, ahead of the updates saying the file
  /// loaded, so an error is judged only once the player has had a moment to settle.
  void _onError(String error) {
    if (_reopener.reopenIfStale()) return;
    _lastError = error;
    if (_verdict != null) return;
    _erredWhileUnplayable = !_playable;
    _verdict = Timer(kPlaybackErrorSettle, _judge);
  }

  void _judge() {
    _verdict = null;
    if (!_playable) {
      api.AppLog.warning(
        api.LogTag.media,
        'The video could not play: $_lastError',
      );
      _onPlaybackError();
      return;
    }
    final when = _erredWhileUnplayable ? 'before it was ready' : 'once ready';
    api.AppLog.debug(
      api.LogTag.media,
      'Ignored a video player error that came $when: $_lastError',
    );
  }

  /// Where the player finds the file; the web fetches all of it here.
  Future<Media> fetch({required void Function(double? progress) onProgress}) =>
      source.open(
        apiClient: _apiClient,
        attachment: _attachment,
        onProgress: onProgress,
      );

  /// Opens [media] paused; the render context comes first because mpv picks its video output when a file opens, so without one the file plays as audio over black.
  ///
  /// [volume] is set before that, since a player starts at full volume.
  Future<void> openPaused(Media media, {required double volume}) async {
    controller;
    if (player.state.volume != volume) await player.setVolume(volume);
    // The row may have gone meanwhile.
    if (_holders == 0) return;
    await player.open(media, play: false);
  }

  /// Takes a share in the playback; every call needs a matching [release].
  void retain() {
    assert(_holders > 0, 'retained after it was disposed');
    _holders++;
  }

  void release() {
    if (--_holders > 0) return;
    _verdict?.cancel();
    unawaited(_errorSub.cancel());
    unawaited(_reopener.dispose());
    unawaited(player.dispose());
    source.dispose();
  }
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Stand-ins for the parts of `media_kit` and the network that a headless test
/// cannot reach, shared by the inline video player's suites.
///
/// Not a `_test.dart` file, so `flutter test` does not try to run it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/attachment_video_player.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_source.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

const videoAttachment = api.Attachment(
  id: 'v1',
  filename: 'clip.mp4',
  contentType: 'video/mp4',
  size: 12000000,
);

/// Mounts one inline video whose source and player are [source] and [player].
Future<void> pumpFakedVideoPlayer(
  WidgetTester tester,
  ScriptedSource source,
  FakePlayer player,
) {
  return tester.pumpWidget(
    ProviderScope(
      overrides: [
        apiProvider.overrideWithValue(
          api.SlimmApi(baseUrl: Uri.parse('http://localhost:1')),
        ),
        attachmentVideoSourceProvider.overrideWithValue(() => source),
        attachmentPlayerProvider.overrideWithValue(() => player),
        attachmentVideoControllerProvider.overrideWithValue((_) {
          player.lifecycle.add('controller');
          return FakeVideoController();
        }),
        attachmentVideoSurfaceProvider.overrideWithValue(
          (player, controller, onToggleFullscreen, onSave, saving) =>
              const SizedBox(key: Key('ready-surface')),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: AttachmentVideoPlayer(attachment: videoAttachment),
        ),
      ),
    ),
  );
}

/// Answers [open] from a script instead of the network, cycling its outcomes.
///
/// Only failing outcomes are scripted: `Player.open` waits on the video
/// controller's GL texture, which a headless test never gets, so a load that
/// succeeds never resolves here and the ready path stays out of reach.
class ScriptedSource implements AttachmentVideoSource {
  ScriptedSource(this.outcomes);

  final List<Object> outcomes;

  /// Set to have [open] never answer.
  bool isHeld = false;
  int opens = 0;
  int cancels = 0;
  bool disposed = false;
  bool stale = false;

  @override
  Future<Media> open({
    required api.SlimmApi apiClient,
    required api.Attachment attachment,
    required void Function(double? progress) onProgress,
  }) async {
    final next = outcomes[opens < outcomes.length ? opens : 0];
    opens += 1;
    if (isHeld) return Completer<Media>().future;
    if (next is Media) return next;
    throw next;
  }

  @override
  bool isStale(api.SlimmApi apiClient) => stale;

  @override
  void cancel() => cancels += 1;

  @override
  void dispose() => disposed = true;
}

/// A [Player] that records its lifecycle and lets a test fire stream events.
///
/// Only what the widget and its token reopener touch is real; anything else
/// throws, so a new dependency on the player fails loudly here.
class FakePlayer implements Player {
  final errors = StreamController<String>.broadcast();
  final playing = StreamController<bool>.broadcast();
  final buffering = StreamController<bool>.broadcast();
  final volumes = StreamController<double>.broadcast();
  final heights = StreamController<int?>.broadcast();
  final lifecycle = <String>[];
  final opened = <Playable>[];
  final autoplay = <bool>[];
  bool disposed = false;
  int pauses = 0;
  int plays = 0;
  PlaylistMode? playlistMode;

  @override
  Future<void> pause() async => pauses += 1;

  @override
  Future<void> setVolume(double volume) async {
    lifecycle.add('volume ${volume.round()}');
    state = state.copyWith(volume: volume);
    volumes.add(volume);
  }

  /// What the real player says once it has read the first picture.
  void reportSize(int width, int height) {
    state = state.copyWith(width: width, height: height);
    heights.add(height);
  }

  @override
  Future<void> play() async => plays += 1;

  @override
  Future<void> setPlaylistMode(PlaylistMode playlistMode) async =>
      this.playlistMode = playlistMode;

  @override
  late final PlayerStream stream = _FakeStream(this);

  /// What the player reports; a test sets a duration to say the file loaded.
  @override
  PlayerState state = const PlayerState();

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    lifecycle.add('open');
    opened.add(playable);
    autoplay.add(play);
  }

  @override
  Future<void> dispose({bool synchronized = true}) async {
    disposed = true;
    await errors.close();
    await playing.close();
    await buffering.close();
    await volumes.close();
    await heights.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// Stands in for the render context a headless test cannot create.
class FakeVideoController implements VideoController {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class _FakeStream implements PlayerStream {
  _FakeStream(this._player);

  final FakePlayer _player;

  @override
  Stream<String> get error => _player.errors.stream;

  @override
  Stream<bool> get playing => _player.playing.stream;

  @override
  Stream<bool> get buffering => _player.buffering.stream;

  @override
  Stream<double> get volume => _player.volumes.stream;

  @override
  Stream<int?> get height => _player.heights.stream;

  @override
  Stream<Duration> get position => const Stream.empty();

  @override
  Stream<Duration> get duration => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

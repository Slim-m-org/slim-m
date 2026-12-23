// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps this viewer's YouTube player on the room's video, position and play
/// state, through nothing but [EmbeddedVideoPlayer].
///
/// The bot is the only authority: a pause, play or seek made in YouTube's own
/// controls, or a pause the app makes because the window left the screen, is
/// this viewer's alone, and steering stops until they rejoin the room. The
/// embed has no fine playback rate, so a drift past two seconds is a seek and
/// anything under it is left alone (decision 0050 section 6's tolerance).
/// See docs/decisions/0050-watch-party-sync-authority-and-direct-play.md.
library;

import 'dart:async';

import '../../video/providers/embedded_video_player.dart';
import 'watch_room.dart';

/// How often the player is compared with the room.
const Duration kYoutubeWatchPoll = Duration(seconds: 1);

/// The spread between viewers the room tolerates before a seek.
const Duration kYoutubeDriftSeeks = Duration(seconds: 2);

/// A seek takes a moment to land, so the next one waits at least this long.
const Duration _kSeekSettle = Duration(seconds: 3);

/// A state change this soon after the sync asked for it is the sync's own.
const Duration _kOwnChange = Duration(seconds: 3);

class YoutubeWatchState {
  const YoutubeWatchState({this.localAt, this.failure});

  /// Where the room is while this viewer watches on their own, else null.
  final Duration? localAt;

  /// Why the video cannot play here, once the player said so.
  final VideoFailed? failure;
}

/// Loads [videoId] at [start] in whatever hosts the player.
typedef WatchVideoLoad =
    Future<void> Function(
      String videoId,
      Duration start,
      String title, {
      bool autoplay,
    });

class YoutubeWatchSync {
  YoutubeWatchSync({
    required EmbeddedVideoPlayer player,
    required WatchVideoLoad load,
    required DateTime Function() clock,
    required String loadedId,
    bool watchingOnOwn = false,
    bool autoplay = true,
    Stream<void>? lost,
  }) : _player = player,
       _load = load,
       _clock = clock,
       _loadedId = loadedId,
       _local = watchingOnOwn,
       _awaitAutoplay = autoplay {
    _events = player.events.listen(_onEvent);
    _lostSub = lost?.listen((_) => _onLost());
  }

  final EmbeddedVideoPlayer _player;
  final WatchVideoLoad _load;
  final DateTime Function() _clock;
  late final StreamSubscription<VideoPlayerEvent> _events;
  StreamSubscription<void>? _lostSub;
  void Function(YoutubeWatchState)? _onChange;

  WatchRoom? _room;
  String _loadedId;
  int? _epoch;
  bool? _playing;
  bool _buffering = false;
  bool _ended = false;
  bool _local;

  /// The player now shows something else, so the room's video has to be loaded again.
  bool _lost = false;

  /// Until the first playing report after a load, which is the embed's own autoplay.
  bool _awaitAutoplay;

  /// What was asked while the player had not yet said whether it plays, once per load.
  bool? _askedUnknown;

  /// Until when a playing report is YouTube starting from a seek of a waiting video, not the viewer.
  DateTime? _seekStartUntil;

  /// A waiting video was already moved to the room's place, whatever it reads back.
  bool _seekedWaiting = false;
  bool? _asked;
  DateTime? _askedAt;
  DateTime? _seekedAt;
  YoutubeWatchState _state = const YoutubeWatchState();
  Timer? _poll;

  YoutubeWatchState get state => _state;

  /// Whether the player last said it plays.
  bool get playing => _playing ?? false;

  /// One listener, the widget that shows the state.
  void onChange(void Function(YoutubeWatchState) listener) =>
      _onChange = listener;

  void _emit(YoutubeWatchState next) {
    _state = next;
    _onChange?.call(next);
  }

  /// Something else took the shared player: steering stops until they rejoin.
  void _onLost() {
    final room = _room;
    _lost = true;
    _local = true;
    _playing = null;
    _emit(YoutubeWatchState(localAt: room?.positionAt(_clock())));
  }

  void start() =>
      _poll ??= Timer.periodic(kYoutubeWatchPoll, (_) => unawaited(step()));

  /// The latest room sample; a new video or epoch is applied at once.
  Future<void> onRoom(WatchRoom room) async {
    final before = _room;
    _room = room;
    final now = _clock();
    if (room.itemId != _loadedId) {
      _loadedId = room.itemId;
      _epoch = room.epoch;
      _awaitAutoplay = room.playing;
      _seekedWaiting = false;
      _askedUnknown = null;
      _playing = null;
      _ended = false;
      _local = false;
      _lost = false;
      _emit(const YoutubeWatchState());
      await _load(
        room.itemId,
        room.positionAt(now),
        room.title,
        autoplay: room.playing,
      );
      return;
    }
    final moved = _epoch != null && _epoch != room.epoch;
    _epoch = room.epoch;
    if (_local) return;
    if (moved) {
      _ended = false;
      await _seek(room.positionAt(now), now);
    }
    if (before?.playing != room.playing || moved) await _follow(room, now);
  }

  /// One comparison of the player with the room.
  Future<void> step() async {
    final room = _room;
    if (room == null || _state.failure != null) return;
    final now = _clock();
    final target = room.positionAt(now);
    if (_local) {
      _emit(YoutubeWatchState(localAt: target));
      return;
    }
    if (_buffering || _ended) return;
    await _follow(room, now);
    final actual = await _player.position();
    final settled =
        _seekedAt == null || now.difference(_seekedAt!) >= _kSeekSettle;
    final cuedAlready = !room.playing && _playing == null && _seekedWaiting;
    if ((target - actual).abs() > kYoutubeDriftSeeks &&
        settled &&
        !cuedAlready) {
      await _seek(target, now);
    }
  }

  Future<void> _follow(WatchRoom room, DateTime now) async {
    if (room.playing == _playing) return;
    if (_playing == null) {
      if (_askedUnknown == room.playing) return;
      _askedUnknown = room.playing;
    }
    final waiting =
        _asked == room.playing &&
        _askedAt != null &&
        now.difference(_askedAt!) < _kOwnChange;
    if (waiting) return;
    _ask(room.playing, now);
    await (room.playing ? _player.play() : _player.pause());
  }

  void _ask(bool playing, DateTime now) {
    _asked = playing;
    _askedAt = now;
    if (playing) _seekStartUntil = null;
  }

  Future<void> _seek(Duration target, DateTime now) async {
    _seekedAt = now;
    final room = _room;
    final waiting = room != null && !room.playing && _playing == null;
    if (waiting) {
      _seekStartUntil = now.add(_kOwnChange);
      _seekedWaiting = true;
    }
    await _player.seekTo(target);
    if (waiting) await _player.pause();
  }

  /// Whether something else took the player; the stage then builds a new sync for a new one.
  bool get lost => _lost;

  /// The video the player was last told to show.
  String get loadedId => _loadedId;

  /// Watches the room again from where it is now.
  Future<void> rejoin() async {
    final room = _room;
    if (room == null || _lost) return;
    final now = _clock();
    _local = false;
    _ended = false;
    _emit(const YoutubeWatchState());
    await _seek(room.positionAt(now), now);
    _ask(room.playing, now);
    await (room.playing ? _player.play() : _player.pause());
  }

  void _onEvent(VideoPlayerEvent event) {
    if (_lost) return;
    final now = _clock();
    switch (event) {
      case VideoPlaying():
        _buffering = false;
        _ended = false;
        _setPlaying(true, now);
      case VideoPaused():
        _buffering = false;
        _setPlaying(false, now);
      case VideoBuffering():
        _buffering = true;
      case VideoEnded():
        _buffering = false;
        _ended = true;
        _playing = false;
      case VideoFailed():
        _emit(YoutubeWatchState(failure: event));
      case VideoReady():
        _askedUnknown = null;
        _asked = null;
        final room = _room;
        if (room != null && !_local) unawaited(_follow(room, now));
      case VideoFullscreenChanged():
        break;
    }
  }

  void _setPlaying(bool playing, DateTime now) {
    _playing = playing;
    final room = _room;
    final askedFor =
        _asked == playing &&
        _askedAt != null &&
        now.difference(_askedAt!) <= _kOwnChange;
    if (askedFor) _asked = null;
    // The embed autoplays every load, which is the sync's own doing too.
    final first = playing && _awaitAutoplay;
    if (playing) {
      _awaitAutoplay = false;
      _seekedWaiting = false;
    }
    final until = _seekStartUntil;
    if (playing &&
        until != null &&
        !now.isAfter(until) &&
        !askedFor &&
        room?.playing != true) {
      _seekStartUntil = null;
      unawaited(_player.pause());
      return;
    }
    if (first && room != null && !_local && !room.playing) {
      _ask(false, now);
      unawaited(_player.pause());
      return;
    }
    if (room == null || _local || askedFor || first) return;
    if (room.playing != playing) {
      _local = true;
      _emit(YoutubeWatchState(localAt: room.positionAt(now)));
    }
  }

  void dispose() {
    _poll?.cancel();
    _onChange = null;
    unawaited(_lostSub?.cancel());
    unawaited(_events.cancel());
  }
}

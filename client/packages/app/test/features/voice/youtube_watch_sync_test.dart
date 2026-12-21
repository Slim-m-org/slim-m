// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A viewer's YouTube player held on the room: a drift past two seconds
/// seeks, the room's play and pause are followed, a change the viewer makes
/// in the player is theirs alone until they rejoin, and a new video loads.
/// See docs/decisions/0050-watch-party-sync-authority-and-direct-play.md.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/video/providers/embedded_video_player.dart';
import 'package:slimm_app/src/features/voice/providers/watch_room.dart';
import 'package:slimm_app/src/features/voice/providers/youtube_watch_sync.dart';

import '../video/fake_video_player.dart';

final _t0 = DateTime.utc(2026, 11, 20, 20);

WatchRoom _room({
  String id = 'dQw4w9WgXcQ',
  bool playing = true,
  Duration position = const Duration(seconds: 30),
  DateTime? sampled,
  int epoch = 1,
}) => WatchRoom(
  botUserId: 'yt',
  provider: api.WatchProvider.youtube,
  itemId: id,
  title: 'A Clip',
  playing: playing,
  position: position,
  sampledAtMs: (sampled ?? _t0).millisecondsSinceEpoch,
  epoch: epoch,
  ttl: const Duration(seconds: 30),
  clockOffset: Duration.zero,
  duration: const Duration(minutes: 4),
);

class _Rig {
  _Rig() {
    sync = YoutubeWatchSync(
      player: player,
      load: (id, start, title, {autoplay = true}) async {
        loads.add((id: id, start: start));
        autoplays.add(autoplay);
      },
      clock: () => now,
      loadedId: 'dQw4w9WgXcQ',
    );
  }

  final player = FakeVideoPlayer();
  final loads = <({String id, Duration start})>[];
  final autoplays = <bool>[];
  DateTime now = _t0;
  late final YoutubeWatchSync sync;

  void advance(Duration by) => now = now.add(by);
}

void main() {
  test(
    'a player more than two seconds off the room seeks, one closer does not',
    () async {
      final rig = _Rig();
      await rig.sync.onRoom(_room());
      rig.player
        ..emit(const VideoPlaying())
        ..reported = const Duration(seconds: 31);
      await rig.sync.step();
      expect(rig.player.reported, const Duration(seconds: 31));

      rig.player.reported = const Duration(seconds: 20);
      rig.advance(const Duration(seconds: 1));
      await rig.sync.step();
      expect(rig.player.reported, const Duration(seconds: 31));
    },
  );

  test('the room pausing pauses the player, and playing plays it', () async {
    final rig = _Rig();
    await rig.sync.onRoom(_room());
    rig.player.emit(const VideoPlaying());
    rig.advance(const Duration(seconds: 5));
    await rig.sync.onRoom(_room(playing: false, sampled: rig.now));
    expect(rig.player.pauses, 1);
    rig.player.emit(const VideoPaused());
    expect(rig.sync.state.localAt, isNull);

    await rig.sync.onRoom(_room(sampled: rig.now));
    expect(rig.player.plays, 2, reason: 'once to start, once to resume');
  });

  test(
    'the autoplay of a load into a paused room is undone, not taken as the viewer playing',
    () async {
      final rig = _Rig();
      await rig.sync.onRoom(_room(playing: false));
      rig.player.emit(const VideoPlaying());
      await rig.sync.step();
      expect(
        rig.player.pauses,
        2,
        reason: 'once on the room, once on the embed autoplaying',
      );
      expect(rig.sync.state.localAt, isNull);
    },
  );

  test(
    'a pause the viewer makes is theirs until they rejoin the room',
    () async {
      final rig = _Rig();
      await rig.sync.onRoom(_room());
      rig.player.emit(const VideoPlaying());
      rig.advance(const Duration(seconds: 10));
      rig.player.emit(const VideoPaused());
      expect(rig.sync.state.localAt, const Duration(seconds: 40));

      rig.player.reported = Duration.zero;
      rig.advance(const Duration(seconds: 2));
      await rig.sync.step();
      expect(rig.player.plays, 1, reason: 'the sync stops steering');
      expect(rig.player.reported, Duration.zero);
      expect(rig.sync.state.localAt, const Duration(seconds: 42));

      await rig.sync.rejoin();
      expect(rig.sync.state.localAt, isNull);
      expect(rig.player.reported, const Duration(seconds: 42));
      expect(rig.player.plays, 2);
    },
  );

  test('a seek in the room moves the player at once', () async {
    final rig = _Rig();
    await rig.sync.onRoom(_room());
    rig.player.emit(const VideoPlaying());
    rig.advance(const Duration(seconds: 1));
    await rig.sync.onRoom(
      _room(position: const Duration(minutes: 2), sampled: rig.now, epoch: 2),
    );
    expect(rig.player.reported, const Duration(minutes: 2));
  });

  test('a new video loads where the room is', () async {
    final rig = _Rig();
    await rig.sync.onRoom(_room());
    await rig.sync.onRoom(
      _room(id: 'jNQXAC9IVRw', position: const Duration(seconds: 3), epoch: 2),
    );
    expect(rig.loads.single, (
      id: 'jNQXAC9IVRw',
      start: const Duration(seconds: 3),
    ));
  });

  test('a video that refuses embedding says so', () async {
    final rig = _Rig();
    await rig.sync.onRoom(_room());
    rig.player.emit(const VideoFailed(150));
    expect(rig.sync.state.failure?.embeddingRefused, isTrue);
  });

  group('after a rebuild on your own', () {
    YoutubeWatchSync own(_Rig rig) => YoutubeWatchSync(
      player: rig.player,
      load: (id, start, title, {autoplay = true}) async =>
          rig.loads.add((id: id, start: start)),
      clock: () => rig.now,
      loadedId: 'dQw4w9WgXcQ',
      watchingOnOwn: true,
      autoplay: false,
    );

    test('a new item from the bot plays and stays on the room', () async {
      final rig = _Rig();
      final sync = own(rig);
      await sync.onRoom(_room());
      expect(sync.state.localAt, isNull, reason: 'until the first step');
      await sync.onRoom(_room(id: 'aqz-KE-bpKQ', sampled: rig.now));
      rig.player.emit(const VideoPlaying());
      expect(rig.player.pauses, 0);
      expect(sync.state.localAt, isNull);
      sync.dispose();
    });

    test(
      'rejoining right after the rebuild plays and stays on the room',
      () async {
        final rig = _Rig();
        final sync = own(rig);
        await sync.onRoom(_room());
        await sync.rejoin();
        final plays = rig.player.plays;
        rig.player.emit(const VideoPlaying());
        expect(rig.player.pauses, 0);
        expect(rig.player.plays, plays);
        expect(sync.state.localAt, isNull);
        sync.dispose();
      },
    );
  });

  test('a late autoplay into a paused room is still undone', () async {
    final rig = _Rig();
    await rig.sync.onRoom(_room(playing: false));
    rig.advance(const Duration(seconds: 20));
    rig.player.emit(const VideoPlaying());
    expect(rig.player.pauses, 2);
    expect(rig.sync.state.localAt, isNull);
  });

  test('a paused room that never reports state is asked once', () async {
    final rig = _Rig();
    rig.player.reported = const Duration(seconds: 30);
    await rig.sync.onRoom(_room(playing: false));
    for (var i = 0; i < 4; i++) {
      rig.advance(const Duration(seconds: 4));
      await rig.sync.step();
    }
    expect(rig.player.pauses, 1);
  });

  test(
    'a play asked before the player was ready is asked again on ready',
    () async {
      final rig = _Rig();
      await rig.sync.onRoom(_room());
      expect(rig.player.plays, 1);
      rig.player.emit(const VideoReady());
      expect(rig.player.plays, 2);
      rig.player.emit(const VideoPlaying());
      rig.player.emit(const VideoReady());
      expect(rig.player.plays, 2, reason: 'nothing to ask once it plays');
    },
  );

  test(
    'a new item loads waiting into a paused room, playing into a live one',
    () async {
      final rig = _Rig();
      await rig.sync.onRoom(_room(id: 'aaaaaaaaaaa', playing: false));
      await rig.sync.onRoom(_room(id: 'bbbbbbbbbbb', epoch: 2));
      expect(rig.autoplays, [false, true]);
    },
  );

  test(
    'a viewer pressing play in a waiting embed goes their own way',
    () async {
      final rig = _Rig();
      await rig.sync.onRoom(_room(id: 'aaaaaaaaaaa', playing: false));
      rig.player.emit(const VideoPlaying());
      expect(rig.player.pauses, 0);
      expect(rig.sync.state.localAt, isNotNull);
    },
  );

  group('a seek of a video that is still waiting', () {
    YoutubeWatchSync waiting(_Rig rig) {
      rig.player.cued = true;
      return YoutubeWatchSync(
        player: rig.player,
        load: (id, start, title, {autoplay = true}) async {},
        clock: () => rig.now,
        loadedId: 'dQw4w9WgXcQ',
        autoplay: false,
      );
    }

    test(
      'a host scrub in a paused room does not start it or go local',
      () async {
        final rig = _Rig();
        final sync = waiting(rig);
        await sync.onRoom(_room(playing: false));
        await sync.onRoom(
          _room(
            playing: false,
            epoch: 2,
            position: const Duration(seconds: 90),
            sampled: rig.now,
          ),
        );
        expect(rig.player.reported, const Duration(seconds: 90));
        expect(rig.player.pauses, greaterThan(0));
        expect(sync.state.localAt, isNull);
        sync.dispose();
      },
    );

    test(
      'rejoining while it waits leaves it paused and with the room',
      () async {
        final rig = _Rig();
        final sync = waiting(rig);
        await sync.onRoom(_room(playing: false));
        await sync.rejoin();
        expect(rig.player.pauses, greaterThan(0));
        expect(sync.state.localAt, isNull);
        sync.dispose();
      },
    );

    test('a drift seek on a paused join does not start it', () async {
      final rig = _Rig();
      final sync = waiting(rig);
      await sync.onRoom(_room(playing: false));
      await sync.step();
      expect(rig.player.reported, const Duration(seconds: 30));
      expect(rig.player.pauses, greaterThan(0));
      expect(sync.state.localAt, isNull);
      sync.dispose();
    });

    test('a play the viewer makes after the seek is still their own', () async {
      final rig = _Rig();
      final sync = waiting(rig);
      await sync.onRoom(_room(playing: false));
      await sync.step();
      rig.advance(const Duration(seconds: 10));
      rig.player.emit(const VideoPlaying());
      expect(sync.state.localAt, isNotNull);
      sync.dispose();
    });

    test(
      'a room resuming right after a scrub plays and stays with the room',
      () async {
        final rig = _Rig();
        final sync = waiting(rig);
        rig.player.emit(const VideoPlaying());
        rig.player.emit(const VideoPaused());
        rig.player.cued = false;
        await sync.onRoom(_room(playing: false));
        await sync.onRoom(
          _room(
            playing: false,
            epoch: 2,
            position: const Duration(seconds: 90),
            sampled: rig.now,
          ),
        );
        rig.advance(const Duration(seconds: 1));
        await sync.onRoom(
          _room(
            position: const Duration(seconds: 90),
            epoch: 2,
            sampled: rig.now,
          ),
        );
        expect(rig.player.plays, greaterThan(0));
        rig.player.emit(const VideoPlaying());
        expect(rig.player.pauses, 0);
        expect(sync.state.localAt, isNull, reason: 'the resume was the room');
        sync.dispose();
      },
    );

    test(
      'a viewer playing soon after a scrub of a started video is their own',
      () async {
        final rig = _Rig();
        final sync = waiting(rig);
        rig.player.emit(const VideoPlaying());
        rig.player.emit(const VideoPaused());
        rig.player.cued = false;
        await sync.onRoom(_room(playing: false));
        await sync.onRoom(
          _room(
            playing: false,
            epoch: 2,
            position: const Duration(seconds: 90),
            sampled: rig.now,
          ),
        );
        rig.advance(const Duration(seconds: 1));
        rig.player.emit(const VideoPlaying());
        expect(sync.state.localAt, isNotNull);
        sync.dispose();
      },
    );

    test(
      'a cued video reading back zero is moved once, not every poll',
      () async {
        final rig = _Rig();
        final sync = waiting(rig);
        rig.player.cuedReadsZero = true;
        await sync.onRoom(_room(playing: false));
        var seeks = 0;
        for (var i = 0; i < 4; i++) {
          rig.advance(const Duration(seconds: 4));
          final before = rig.player.reported;
          rig.player.reported = Duration.zero;
          await sync.step();
          if (rig.player.reported != Duration.zero) seeks++;
          rig.player.reported = before;
        }
        expect(seeks, 1);
        sync.dispose();
      },
    );
  });
}

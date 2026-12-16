// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// [activeShares] ordering and focus, and the stop-watching state that ends
/// with the share it was chosen for.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';
import 'package:slimm_rtc/rtc.dart';

VoiceParticipant _p(String id, {bool local = false, bool sharing = true}) =>
    VoiceParticipant(
      identity: id,
      name: id,
      isLocal: local,
      isSpeaking: false,
      isMuted: false,
      isScreenSharing: sharing,
    );

List<String> _ids(List<VoiceParticipant> l) => [for (final p in l) p.identity];

void main() {
  final roster = [
    _p('me', local: true),
    _p('a'),
    _p('idle', sharing: false),
    _p('b'),
  ];

  test('remote sharers in roster order, then local', () {
    expect(_ids(activeShares(roster)), ['a', 'b', 'me']);
  });

  test('a focused sharer comes first, the rest keep their order', () {
    expect(_ids(activeShares(roster, focusedIdentity: 'b')), ['b', 'a', 'me']);
    expect(_ids(activeShares(roster, focusedIdentity: 'me')), ['me', 'a', 'b']);
  });

  test('a focus on someone not sharing changes nothing', () {
    expect(_ids(activeShares(roster, focusedIdentity: 'idle')), [
      'a',
      'b',
      'me',
    ]);
  });

  test('stopped sharers drop out of the stage', () {
    expect(_ids(activeShares(roster, stopped: {'a'})), ['b', 'me']);
  });

  test('stop and watch report the blocked share keys', () {
    final applied = <Set<String>>[];
    final c = StreamWatchController(applied.add, screenShare: true);
    c.stop('a');
    expect(c.state.stopped, {'a'});
    expect(applied.last, {'screen:a'});
    c.watch('a');
    expect(c.state.stopped, isEmpty);
    expect(applied.last, isEmpty);
  });

  test('stopping the focused share clears the focus', () {
    final c = StreamWatchController((_) {}, screenShare: true);
    c.focus('a');
    c.stop('a');
    expect(c.state.focused, isNull);
  });

  test('the mini player skips a stopped share for the next feed', () {
    final people = [_p('a'), _p('b')];
    expect(pickMiniPlayerFeed(people)!.identity, 'a');
    expect(pickMiniPlayerFeed(people, stoppedShares: {'a'})!.identity, 'b');
    expect(pickMiniPlayerFeed(people, stoppedShares: {'a', 'b'}), isNull);
  });

  test('a floating feed never falls back to a camera the viewer hid', () {
    const people = [
      VoiceParticipant(
        identity: 'a',
        name: 'A',
        isSpeaking: false,
        isMuted: false,
        isLocal: false,
        isScreenSharing: false,
        isCameraOn: true,
      ),
    ];
    expect(pickMiniPlayerFeed(people)!.kind, FeedKind.camera);
    expect(pickMiniPlayerFeed(people, stoppedCameras: {'a'}), isNull);
  });

  test('a player that gives up hands its watcher the share', () {
    final c = StreamWatchController(
      (_) {},
      screenShare: true,
      autoWatch: () => false,
    )..prune({'bot'});
    c.hold('bot');
    c.release('bot');
    expect(c.state.unwatched('bot'), isFalse);

    c.stop('bot');
    c.hold('bot');
    c.release('bot');
    expect(c.state.unwatched('bot'), isTrue, reason: 'a hide still wins');
  });

  test('a saved hide never greys your own preview', () {
    final c = StreamWatchController((_) {}, screenShare: false)
      ..stop('me')
      ..prune({'me'}, self: {'me'});
    expect(c.state.unwatched('me'), isFalse);
  });
}

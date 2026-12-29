// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which watched share the mini-player carries: focus, the talking sharer, and no flicker.
library;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_rtc/rtc.dart';

VoiceParticipant _p(
  String id, {
  bool share = true,
  bool talking = false,
  bool camera = false,
  bool local = false,
}) => VoiceParticipant(
  identity: id,
  name: id,
  isSpeaking: talking,
  isMuted: false,
  isLocal: local,
  isScreenSharing: share,
  isCameraOn: camera,
);

final _roster = StateProvider<List<VoiceParticipant>>((_) => const []);

class _Rig {
  _Rig(List<VoiceParticipant> start) {
    container = ProviderContainer(
      overrides: [
        voiceParticipantsProvider.overrideWith((ref) => ref.watch(_roster)),
        shareWatchProvider.overrideWith(
          (ref) => StreamWatchController((_) {}, screenShare: true),
        ),
      ],
    );
    container.read(_roster.notifier).state = start;
    container.listen(miniPlayerFeedProvider, (_, _) {});
  }

  late final ProviderContainer container;

  set roster(List<VoiceParticipant> v) =>
      container.read(_roster.notifier).state = v;
  StreamWatchController get watch =>
      container.read(shareWatchProvider.notifier);
  String? get shown => container.read(miniPlayerFeedProvider)?.identity;
}

void _run(void Function(FakeAsync async) body) => fakeAsync(body);

void main() {
  test('starts on the first watched share in roster order', () {
    _run((async) {
      final rig = _Rig([_p('a'), _p('b')]);
      expect(rig.shown, 'a');
    });
  });

  test('the floating window carries the same share as the card', () {
    _run((async) {
      final rig = _Rig([_p('a'), _p('b')]);
      rig.container.listen(floatingFeedProvider, (_, _) {});
      rig.watch.focus('b');
      expect(rig.shown, 'b');
      expect(rig.container.read(floatingFeedProvider)?.identity, 'b');
    });
  });

  test('a camera alone gets no card, a share does', () {
    _run((async) {
      final rig = _Rig([_p('a', share: false, camera: true)]);
      expect(rig.shown, isNull);
      rig.roster = [_p('a', share: false, camera: true), _p('b')];
      expect(rig.shown, 'b');
    });
  });

  test('your own share and a hidden share never show', () {
    _run((async) {
      final rig = _Rig([_p('me', local: true), _p('a')]);
      expect(rig.shown, 'a');
      rig.watch.stop('a');
      expect(rig.shown, isNull);
    });
  });

  test('the focused share wins over a talking one', () {
    _run((async) {
      final rig = _Rig([_p('a'), _p('b'), _p('c', talking: true)]);
      rig.watch.focus('b');
      expect(rig.shown, 'b');
      async.elapse(const Duration(seconds: 5));
      expect(rig.shown, 'b');
      rig.watch.focus(null);
      expect(rig.shown, 'b', reason: 'stays on the last one shown');
    });
  });

  test('follows a sharer only after two seconds of talking', () {
    _run((async) {
      final rig = _Rig([_p('a'), _p('b')]);
      rig.roster = [_p('a'), _p('b', talking: true)];
      async.elapse(const Duration(milliseconds: 1900));
      expect(rig.shown, 'a');
      async.elapse(const Duration(milliseconds: 200));
      expect(rig.shown, 'b');
    });
  });

  test('a short burst of talking never switches', () {
    _run((async) {
      final rig = _Rig([_p('a'), _p('b')]);
      for (var i = 0; i < 5; i++) {
        rig.roster = [_p('a'), _p('b', talking: true)];
        async.elapse(const Duration(milliseconds: 1000));
        rig.roster = [_p('a'), _p('b')];
        async.elapse(const Duration(milliseconds: 500));
      }
      expect(rig.shown, 'a');
    });
  });

  test('the shown sharer talking too keeps the card where it is', () {
    _run((async) {
      final rig = _Rig([_p('a'), _p('b')]);
      rig.roster = [_p('a', talking: true), _p('b', talking: true)];
      async.elapse(const Duration(seconds: 5));
      expect(rig.shown, 'a');
    });
  });

  test('with nobody talking it stays on the last one shown', () {
    _run((async) {
      final rig = _Rig([_p('a'), _p('b')]);
      rig.roster = [_p('a'), _p('b', talking: true)];
      async.elapse(const Duration(seconds: 3));
      rig.roster = [_p('a'), _p('b')];
      async.elapse(const Duration(seconds: 10));
      expect(rig.shown, 'b');
    });
  });

  test('moves to the next at once when the shown share ends or is hidden', () {
    _run((async) {
      final rig = _Rig([_p('a'), _p('b'), _p('c')]);
      rig.roster = [_p('a', share: false), _p('b'), _p('c')];
      expect(rig.shown, 'b');
      rig.watch.stop('b');
      expect(rig.shown, 'c');
      rig.watch.stop('c');
      expect(rig.shown, isNull);
    });
  });

  test('the floating window keeps the camera fallback', () {
    final feed = pickMiniPlayerFeed([_p('a', share: false, camera: true)]);
    expect(feed?.kind, FeedKind.camera);
  });
}

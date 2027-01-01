// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who is announced as joining or leaving, over a scripted roster.
library;

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/flap_gate.dart';
import 'package:slimm_app/src/features/voice/providers/call_arrivals.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';

VoiceParticipant person(String id, {bool local = false}) => VoiceParticipant(
  identity: id,
  name: id.split('-').last,
  isSpeaking: false,
  isMuted: false,
  isLocal: local,
  isScreenSharing: false,
);

final _me = person('u-me', local: true);
final _ada = person('u-Ada');

VoiceState call(
  List<String> others, {
  VoiceSessionState state = VoiceSessionState.connected,
  bool reconnecting = false,
  bool rejoining = false,
  String channel = 'c1',
}) => VoiceState(
  channelId: channel,
  state: state,
  reconnecting: reconnecting,
  rejoining: rejoining,
  participants: [_me, _ada, for (final id in others) person('u-$id')],
);

class Call {
  Call(this.async, {VoiceState? initial}) {
    container = ProviderContainer(
      overrides: [
        voiceControllerProvider.overrideWith(
          (ref) => voice = FakeVoiceController(
            ref,
            initial: initial ?? call(const []),
          ),
        ),
      ],
    );
    container.listen(callArrivalsProvider, (_, next) {
      for (final p in next.announceJoined) {
        if (next.announceSerial > serial) announced.add(p.name);
      }
      serial = next.announceSerial;
    });
  }

  final FakeAsync async;
  late final ProviderContainer container;
  late FakeVoiceController voice;
  final announced = <String>[];
  int serial = 0;

  CallArrivals get now => container.read(callArrivalsProvider);
  List<String> get joined => [for (final p in now.joined) p.name];
  List<String> get left => [for (final p in now.left) p.name];

  void show(VoiceState next) {
    voice.show(next);
    async.flushMicrotasks();
  }

  void wait(Duration time) => async.elapse(time);
}

void scripted(String name, void Function(Call) body, {VoiceState? initial}) {
  test(name, () {
    fakeAsync((async) {
      final script = Call(async, initial: initial);
      body(script);
      script.container.dispose();
      async.flushTimers();
    });
  });
}

void main() {
  scripted('those already there are not announced', (c) {
    c.show(call(const []));
    c.wait(const Duration(seconds: 10));
    expect(c.joined, isEmpty);
    expect(c.left, isEmpty);
  });

  scripted('a join shows for four seconds, then goes', (c) {
    c.show(call(const ['Kiki']));
    expect(c.joined, ['Kiki']);
    c.wait(kArrivalShown - const Duration(milliseconds: 1));
    expect(c.joined, ['Kiki']);
    c.wait(const Duration(milliseconds: 2));
    expect(c.joined, isEmpty);
    expect(c.announced, ['Kiki']);
  });

  scripted('several at once fold into one notice', (c) {
    c.show(call(const ['Kiki']));
    c.wait(const Duration(seconds: 2));
    c.show(call(const ['Kiki', 'Taka']));
    expect(callArrivalLine(c.now.joined, 'joined'), 'Kiki and Taka joined');
    c.show(call(const ['Kiki', 'Taka', 'Bo', 'Cy']));
    expect(callArrivalLine(c.now.joined, 'joined'), 'Kiki and 3 others joined');
    expect(c.announced, ['Kiki', 'Taka', 'Bo', 'Cy']);
  });

  test('names give way before the line does, and two both give way', () {
    String? fit(List<String> names, int room) => callArrivalFit(
      [for (final name in names) (id: name, name: name)],
      'joined',
      (line) => line.length <= room,
    );
    const two = ['Christopher', 'Maximilian'];
    expect(fit(two, 40), 'Christopher and Maximilian joined');
    expect(fit(two, 26), 'Christ\u2026 and Maximi\u2026 joined');
    expect(fit(two, 24), 'Chri\u2026 and 1 other joined');
    expect(fit(two, 23), 'Chr\u2026 and 1 other joined');
    expect(fit(two, 20), 'Chr\u2026 and Max\u2026 joined');
    expect(fit(two, 9), isNull);
    expect(
      fit(['Christopher', 'Bo', 'Cy'], 24),
      'Chr\u2026 and 2 others joined',
    );
    expect(fit(['Bo'], 9), 'Bo joined');
  });

  scripted('a leave is said once it has lasted', (c) {
    c.show(call(const ['Kiki']));
    c.wait(const Duration(seconds: 5));
    c.show(call(const []));
    c.wait(kArrivalLeaveGrace - const Duration(milliseconds: 1));
    expect(c.left, isEmpty);
    c.wait(const Duration(milliseconds: 2));
    expect(c.left, ['Kiki']);
    c.wait(kArrivalShown);
    expect(c.left, isEmpty);
  });

  scripted('someone seen to leave after a reconnect is new when back', (c) {
    c.show(call(const ['Kiki']));
    c.wait(const Duration(seconds: 5));
    c.show(call(const ['Kiki'], reconnecting: true));
    c.show(call(const ['Kiki']));
    c.wait(kArrivalSettle + const Duration(seconds: 1));
    c.show(call(const []));
    c.wait(kArrivalLeaveGrace + kFlapQuiet);
    c.show(call(const ['Kiki']));
    expect(c.announced, ['Kiki', 'Kiki']);
  });

  scripted('a connection that keeps dropping is not announced again', (c) {
    c.show(call(const ['Kiki']));
    c.wait(const Duration(seconds: 5));
    c.show(call(const []));
    c.wait(kArrivalLeaveGrace + const Duration(seconds: 1));
    expect(c.left, ['Kiki']);
    for (var i = 0; i < 3; i++) {
      c.show(call(const ['Kiki']));
      c.wait(const Duration(seconds: 2));
      expect(c.joined, isEmpty);
      c.show(call(const []));
      c.wait(kArrivalLeaveGrace + const Duration(seconds: 1));
      expect(c.left, isEmpty);
    }
    expect(c.announced, ['Kiki']);
  });

  scripted('dropping and coming back makes no noise', (c) {
    c.show(call(const ['Kiki']));
    c.wait(const Duration(seconds: 5));
    for (var i = 0; i < 3; i++) {
      c.show(call(const []));
      c.wait(const Duration(seconds: 3));
      c.show(call(const ['Kiki']));
      expect(c.joined, isEmpty);
    }
    c.wait(const Duration(seconds: 20));
    expect(c.left, isEmpty);
    expect(c.announced, ['Kiki']);
  });

  scripted('my own join is silent while the room fills in', (c) {
    c.show(call(const [], state: VoiceSessionState.connected));
    c.wait(const Duration(seconds: 1));
    c.show(call(const ['Kiki', 'Taka']));
    expect(c.joined, isEmpty);
    c.wait(kArrivalSettle);
    c.show(call(const ['Kiki', 'Taka', 'Bo']));
    expect(c.joined, ['Bo']);
  }, initial: const VoiceState(channelId: 'c1'));

  for (final (name, away) in [
    ('reconnect', call(const ['Kiki'], reconnecting: true)),
    ('rejoin after a server restart', call(const [], rejoining: true)),
    (
      'dropped connection',
      const VoiceState(channelId: 'c1', state: VoiceSessionState.failed),
    ),
  ]) {
    scripted('my own $name announces nobody who was there', (c) {
      c.show(call(const ['Kiki', 'Taka']));
      c.wait(const Duration(seconds: 10));
      c.announced.clear();
      c.show(away);
      c.wait(const Duration(seconds: 10));
      // The roster is rebuilt one person at a time, some well after the call is up again.
      c.show(call(const []));
      c.wait(const Duration(seconds: 2));
      c.show(call(const ['Taka']));
      c.wait(const Duration(seconds: 10));
      c.show(call(const ['Kiki', 'Taka']));
      c.wait(const Duration(seconds: 10));
      expect(c.announced, isEmpty);
      expect(c.joined, isEmpty);
      expect(c.left, isEmpty);
    });
  }

  scripted('someone new after a reconnect is still announced', (c) {
    c.show(call(const [], reconnecting: true));
    c.show(call(const []));
    c.wait(kArrivalSettle);
    c.show(call(const ['Kiki']));
    expect(c.joined, ['Kiki']);
  });

  scripted('switching call starts over', (c) {
    c.show(call(const ['Kiki'], channel: 'c2'));
    c.wait(const Duration(seconds: 1));
    c.show(call(const ['Kiki', 'Taka'], channel: 'c2'));
    expect(c.joined, isEmpty);
    expect(c.left, isEmpty);
  });

  scripted('the /tts voice is not an arrival', (c) {
    c.show(
      call(const []).copyWith(
        participants: [_me, _ada, person('${kSpeechIdentityPrefix}u-Ada')],
      ),
    );
    expect(c.joined, isEmpty);
  });

  // The chimes' rule: nothing while more than eight are in the call, this one counted.
  scripted('a call of nine says nothing, one of eight does', (c) {
    final six = [for (var i = 0; i < 5; i++) 'p$i'];
    c.show(call(six));
    c.wait(const Duration(seconds: 30));
    c.show(call([...six, 'eighth']));
    expect(c.joined.last, 'eighth');
    c.wait(const Duration(seconds: 30));
    c.show(call([...six, 'eighth', 'ninth']));
    expect(c.joined, isEmpty);
    c.wait(const Duration(seconds: 30));
    c.show(call([...six, 'eighth', 'ninth', 'tenth']));
    c.wait(const Duration(seconds: 1));
    c.show(call([...six, 'eighth', 'ninth']));
    c.wait(kArrivalLeaveGrace);
    expect(c.left, isEmpty);
  });

  scripted('an announcement is claimed once', (c) {
    c.show(call(const ['Kiki']));
    final notifier = c.container.read(callArrivalsProvider.notifier);
    expect(notifier.claimAnnouncement(c.now.announceSerial), isTrue);
    expect(notifier.claimAnnouncement(c.now.announceSerial), isFalse);
  });

  scripted('two drops in a row lose nobody', (c) {
    c.show(call(const ['Kiki', 'Taka']));
    c.wait(const Duration(seconds: 10));
    c.announced.clear();
    c.show(call(const ['Kiki', 'Taka'], reconnecting: true));
    c.wait(const Duration(seconds: 3));
    c.show(call(const []));
    c.wait(const Duration(seconds: 2));
    c.show(call(const [], reconnecting: true));
    c.wait(const Duration(seconds: 3));
    c.show(call(const []));
    c.wait(const Duration(seconds: 6));
    c.show(call(const ['Kiki', 'Taka']));
    expect(c.announced, isEmpty);
  });

  scripted('a second drop within the memory is not cut short by the first', (
    c,
  ) {
    c.show(call(const ['Kiki']));
    c.wait(const Duration(seconds: 10));
    c.announced.clear();
    c.show(call(const ['Kiki'], reconnecting: true));
    c.wait(const Duration(seconds: 3));
    c.show(call(const ['Kiki']));
    c.wait(const Duration(seconds: 15));
    c.show(call(const ['Kiki'], reconnecting: true));
    c.wait(kArrivalRemember);
    c.show(call(const []));
    c.wait(const Duration(seconds: 6));
    c.show(call(const ['Kiki']));
    expect(c.announced, isEmpty);
  });

  scripted('opened during my reconnect, those from before it are not new', (c) {
    c.show(call(const []));
    c.wait(const Duration(seconds: 6));
    c.show(call(const ['Kiki']));
    expect(c.announced, isEmpty);
  }, initial: call(const ['Kiki'], reconnecting: true));

  test('opened just after a join, a roster still filling up is silent', () {
    fakeAsync((async) {
      final initial = call(const []).copyWith(joinedAt: clock.now());
      async.elapse(const Duration(seconds: 1));
      final c = Call(async, initial: initial);
      c.wait(const Duration(seconds: 1));
      c.show(call(const ['Kiki']));
      expect(c.announced, isEmpty);
      c.wait(kArrivalSettle);
      c.show(call(const ['Kiki', 'Taka']));
      expect(c.announced, ['Taka']);
      c.container.dispose();
      async.flushTimers();
    });
  });

  scripted('somebody in the leave grace at a drop is still remembered', (c) {
    c.show(call(const ['Kiki']));
    c.wait(const Duration(seconds: 10));
    c.announced.clear();
    c.show(call(const []));
    c.wait(const Duration(seconds: 1));
    c.show(call(const [], reconnecting: true));
    c.wait(const Duration(seconds: 1));
    c.show(call(const []));
    c.wait(const Duration(seconds: 8));
    c.show(call(const ['Kiki']));
    expect(c.announced, isEmpty);
  });

  scripted('a leave waiting out its grace is dropped by an outage', (c) {
    c.show(call(const ['Kiki']));
    c.wait(const Duration(seconds: 10));
    c.show(call(const []));
    c.wait(const Duration(seconds: 1));
    c.show(call(const [], reconnecting: true));
    c.wait(kArrivalLeaveGrace);
    expect(c.left, isEmpty);
  });
}

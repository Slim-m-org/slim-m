// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose hand going up is news: once each, never for one that was up already or came back with its
/// owner's connection, and never one's own.
library;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/call_arrivals.dart';
import 'package:slimm_app/src/features/voice/providers/hand_news.dart';

import 'raised_hand_rig.dart';

void main() {
  late HandRig rig;
  late ProviderContainer container;

  List<String> told() => [
    for (final person in container.read(handNewsProvider).people) person.name,
  ];

  void scripted(String name, void Function(FakeAsync time) body) =>
      test(name, () {
        fakeAsync((time) {
          rig = HandRig();
          container = ProviderContainer(overrides: rig.overrides);
          container.listen(handNewsProvider, (_, _) {});
          body(time);
          container.dispose();
          time.flushTimers();
        });
      });

  final ada = handPerson('Ada', hand: 5);
  final bo = handPerson('Bo', hand: 9);

  scripted('a hand that was up before is not news, the next one is', (time) {
    rig.others([ada, handPerson('Bo')]);
    time.flushMicrotasks();
    expect(told(), isEmpty);
    time.elapse(kArrivalSettle);
    rig.others([ada, bo]);
    time.flushMicrotasks();
    expect(told(), ['Bo']);
    time.elapse(kArrivalShown);
    expect(told(), isEmpty);
  });

  scripted('two at once are told together, and a lowered one is dropped', (
    time,
  ) {
    time.elapse(kArrivalSettle);
    rig.others([ada, bo]);
    time.flushMicrotasks();
    expect(told(), ['Ada', 'Bo']);
    rig.others([handPerson('Ada'), bo]);
    time.flushMicrotasks();
    expect(told(), ['Bo']);
  });

  scripted('a hand back with its owner says nothing, a new one does', (time) {
    time.elapse(kArrivalSettle);
    rig.others([ada]);
    time.elapse(kArrivalShown);
    rig.others([]);
    time.elapse(kArrivalShown);
    rig.others([ada]);
    time.flushMicrotasks();
    expect(told(), isEmpty);
    rig.others([handPerson('Ada')]);
    rig.others([handPerson('Ada', hand: 20)]);
    time.flushMicrotasks();
    expect(told(), ['Ada']);
  });

  scripted("one's own hand is no news", (time) {
    time.elapse(kArrivalSettle);
    rig.voice.show(HandRig.call(mine: 4));
    time.flushMicrotasks();
    expect(told(), isEmpty);
  });
}

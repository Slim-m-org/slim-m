// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show LogLevel;
import 'package:slimm_rtc/src/call_engine.dart';
import 'package:slimm_rtc/src/low_delay_call.dart';

import 'support/session_fakes.dart';

class _RoomIn extends ConnectlessRoom {
  _RoomIn(this.connectionState);

  @override
  final lk.ConnectionState connectionState;
}

void main() {
  late List<String> steps;
  late bool sending;
  late bool failNegotiation;
  late LowDelayCall call;

  setUp(() {
    steps = [];
    sending = true;
    failNegotiation = false;
    call = LowDelayCall(
      LowDelayCallHost(
        applyGate: () async => steps.add('gate ${call.on}'),
        sending: () => sending,
        renegotiate: () async {
          steps.add('negotiate ${call.frameMs}');
          if (failNegotiation) throw StateError('closed');
        },
        diag: (line, {level = LogLevel.info}) {
          if (level == LogLevel.warning) steps.add('warned');
        },
      ),
    );
  });

  test('a switch during a call sets the gate, then asks for a new answer',
      () async {
    await call.set(true);
    await call.set(false);
    expect(
        steps, ['gate true', 'negotiate 10', 'gate false', 'negotiate null']);
  });

  test('the same choice again does nothing', () async {
    await call.set(false);
    expect(steps, isEmpty);
  });

  test('without a published microphone nothing is negotiated', () async {
    sending = false;
    await call.set(true);
    expect(steps, ['gate true']);
    expect(call.frameMs, kLowDelayFrameMs);
  });

  test('a failed negotiation keeps the choice for the next publish', () async {
    failNegotiation = true;
    await call.set(true);
    expect(steps, ['gate true', 'negotiate 10', 'warned']);
    expect(call.on, isTrue);
  });

  test('no offer is added while the call reconnects', () {
    for (final state in lk.ConnectionState.values) {
      expect(negotiable(_RoomIn(state)), state == lk.ConnectionState.connected);
    }
    expect(negotiable(null), isFalse);
  });
}

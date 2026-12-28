// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_platform/platform.dart';

const _channelName = 'top.npcserver.slimm/calls';

void _mock(Future<Object?> Function(MethodCall call)? handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(_channelName), handler);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => _mock(null));

  test('a non-Android platform never touches the channel', () async {
    final service = CallService(isAndroid: false);
    await expectLater(
      service.update(const CallServiceState(call: true)),
      completes,
    );
  });

  test('forwards the state, and skips a repeat of it', () async {
    final calls = <MethodCall>[];
    _mock((call) async {
      calls.add(call);
      return null;
    });
    final service = CallService(isAndroid: true);

    await service.update(const CallServiceState(call: true));
    await service.update(const CallServiceState(call: true));
    await service.update(const CallServiceState(call: true, camera: true));
    await service.update(const CallServiceState());

    expect(calls.map((c) => c.method).toSet(), {'updateCallService'});
    expect(calls.map((c) => c.arguments).toList(), [
      {'call': true, 'camera': false, 'share': false},
      {'call': true, 'camera': true, 'share': false},
      {'call': false, 'camera': false, 'share': false},
    ]);
  });

  test('a missing native handler is swallowed', () async {
    final service = CallService(isAndroid: true);
    await expectLater(
      service.update(const CallServiceState(call: true)),
      completes,
    );
  });

  test('a start the platform refuses is retried by the same state', () async {
    var accept = false;
    var sent = 0;
    _mock((call) async {
      sent++;
      return accept;
    });
    final service = CallService(isAndroid: true);

    await service.update(const CallServiceState(call: true));
    await service.update(const CallServiceState(call: true));
    expect(sent, 2);

    accept = true;
    await service.update(const CallServiceState(call: true));
    await service.update(const CallServiceState(call: true));
    expect(sent, 3);
  });

  test('a repeat waits for the same answer as the first', () async {
    final answer = Completer<bool>();
    _mock((call) => answer.future);
    final service = CallService(isAndroid: true);
    const sharing = CallServiceState(call: true, share: true);
    final heard = <bool>[];
    unawaited(service.update(sharing).then(heard.add));
    unawaited(service.update(sharing).then(heard.add));
    await Future<void>.delayed(Duration.zero);
    expect(heard, isEmpty);
    answer.complete(false);
    await Future<void>.delayed(Duration.zero);
    expect(heard, [false, false]);
  });

  test('after a refused share the call alone is sent again', () async {
    final sent = <Object?>[];
    _mock((call) async {
      sent.add((call.arguments as Map)['share']);
      return (call.arguments as Map)['share'] != true;
    });
    final service = CallService(isAndroid: true);
    await service.update(const CallServiceState(call: true));
    await service.update(const CallServiceState(call: true, share: true));
    await service.update(const CallServiceState(call: true));
    expect(sent, [false, true, false]);
  });

  test('a thrown native start is retried by the same state', () async {
    var fail = true;
    var sent = 0;
    _mock((call) async {
      sent++;
      if (fail) throw PlatformException(code: 'start_failed');
      return true;
    });
    final service = CallService(isAndroid: true);

    await service.update(const CallServiceState(call: true));
    fail = false;
    await service.update(const CallServiceState(call: true));
    await service.update(const CallServiceState(call: true));
    expect(sent, 2);
  });
}

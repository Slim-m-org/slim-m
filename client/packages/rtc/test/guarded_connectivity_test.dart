// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:async';

import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show LogLevel;
import 'package:slimm_rtc/rtc.dart';

class _Probe extends ConnectivityPlatform {
  _Probe(this.check);
  final Future<List<ConnectivityResult>> Function() check;
  final changes = StreamController<List<ConnectivityResult>>.broadcast();

  @override
  Future<List<ConnectivityResult>> checkConnectivity() => check();

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => changes.stream;
}

const _short = Duration(milliseconds: 50);

void main() {
  test('a probe that throws reads as online', () async {
    final guarded = GuardedConnectivity(
      _Probe(() async => throw StateError('no NetworkManager')),
      timeout: _short,
    );
    expect(await guarded.checkConnectivity(), [ConnectivityResult.other]);
  });

  test('a probe that never answers reads as online after the timeout',
      () async {
    final guarded = GuardedConnectivity(
      _Probe(() => Completer<List<ConnectivityResult>>().future),
      timeout: _short,
    );
    expect(await guarded.checkConnectivity(), [ConnectivityResult.other]);
  });

  test('an uncaught zone error from the probe does not escape', () async {
    final guarded = GuardedConnectivity(
      _Probe(() {
        Future<void>.error(StateError('socket gone'));
        return Completer<List<ConnectivityResult>>().future;
      }),
      timeout: _short,
    );
    expect(await guarded.checkConnectivity(), [ConnectivityResult.other]);
  });

  test('a real answer passes through, including offline', () async {
    final guarded = GuardedConnectivity(
      _Probe(() async => [ConnectivityResult.none]),
      timeout: _short,
    );
    expect(await guarded.checkConnectivity(), [ConnectivityResult.none]);
  });

  group('an offline answer', () {
    final call = Uri.parse('wss://livekit.example');

    test('while the call host answers reads as online, and says so', () async {
      final lines = <String>[];
      final reached = <Uri>[];
      final guarded = GuardedConnectivity(
        _Probe(() async => [ConnectivityResult.none]),
        timeout: _short,
        log: (line, {level = LogLevel.info}) => lines.add(line),
        reach: (url, _) async {
          reached.add(url);
          return true;
        },
      )..callUrl = call;
      expect(await guarded.checkConnectivity(), [ConnectivityResult.other]);
      expect(reached, [call]);
      expect(lines.single, contains('livekit.example'));
    });

    test('while the call host is unreachable stays offline', () async {
      final guarded = GuardedConnectivity(
        _Probe(() async => [ConnectivityResult.none]),
        timeout: _short,
        reach: (_, __) async => false,
      )..callUrl = call;
      expect(await guarded.checkConnectivity(), [ConnectivityResult.none]);
    });

    test('that a second ask contradicts takes the second answer', () async {
      final answers = [
        [ConnectivityResult.none],
        [ConnectivityResult.ethernet],
      ];
      var reached = 0;
      final guarded = GuardedConnectivity(
        _Probe(() async => answers.removeAt(0)),
        timeout: _short,
        reach: (_, __) async => ++reached > 0,
      )..callUrl = call;
      expect(await guarded.checkConnectivity(), [ConnectivityResult.ethernet]);
      expect(reached, 0);
    });

    test('with no call to check against passes through', () async {
      final guarded = GuardedConnectivity(
        _Probe(() async => const []),
        timeout: _short,
        reach: (_, __) async => true,
      );
      expect(await guarded.checkConnectivity(), isEmpty);
    });
  });

  test('an online answer never dials the call host', () async {
    var reached = 0;
    final guarded = GuardedConnectivity(
      _Probe(() async => [ConnectivityResult.wifi]),
      timeout: _short,
      reach: (_, __) async => ++reached > 0,
    )..callUrl = Uri.parse('wss://livekit.example');
    expect(await guarded.checkConnectivity(), [ConnectivityResult.wifi]);
    expect(reached, 0);
  });

  test('dialling points the installed guard at the call', () {
    final previous = ConnectivityPlatform.instance;
    addTearDown(() => ConnectivityPlatform.instance = previous);
    final guarded = GuardedConnectivity(_Probe(() async => const []));
    ConnectivityPlatform.instance = guarded;
    GuardedConnectivity.dialling(Uri.parse('wss://livekit.example:7880'));
    expect(guarded.callUrl, Uri.parse('wss://livekit.example:7880'));
  });

  test('a degraded probe stops listening to the broken source', () async {
    final probe = _Probe(() async => throw StateError('no bus'));
    final guarded = GuardedConnectivity(probe, timeout: _short);
    await guarded.checkConnectivity();
    expect(await guarded.onConnectivityChanged.isEmpty, isTrue);
    expect(probe.changes.hasListener, isFalse);
  });

  test('a healthy probe forwards its changes', () async {
    final probe = _Probe(() async => [ConnectivityResult.wifi]);
    final guarded = GuardedConnectivity(probe, timeout: _short);
    await guarded.checkConnectivity();
    final next = guarded.onConnectivityChanged.first;
    probe.changes.add([ConnectivityResult.none]);
    expect(await next, [ConnectivityResult.none]);
  });
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `watchCallOwnership` takes over only when the last other account's call
/// ends, never while one starts or goes on.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/accounts/providers/account_host.dart';
import 'package:slimm_app/src/features/accounts/providers/account_providers.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/voice/providers/call_owner.dart';

class _Host extends ChangeNotifier implements AccountHost {
  @override
  final List<AccountRuntime> runtimes = [];

  void changed() => notifyListeners();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _ref = Provider<Ref>((ref) => ref);

void main() {
  late _Host host;
  late AccountRuntime other;
  late ProviderContainer mine;
  var takeOvers = 0;

  AccountRuntime runtime(ProviderContainer container) => AccountRuntime(
    AccountSlot(chooseServer: (_, _) => throw UnimplementedError()),
    container,
  );

  setUp(() {
    takeOvers = 0;
    host = _Host();
    mine = ProviderContainer(
      overrides: [accountHostProvider.overrideWithValue(host)],
    );
    final theirs = ProviderContainer();
    addTearDown(mine.dispose);
    addTearDown(theirs.dispose);
    other = runtime(theirs);
    host.runtimes.addAll([runtime(mine), other]);
  });

  void Function() watch() =>
      watchCallOwnership(mine.read(_ref), () => takeOvers++)!;

  void otherInCall(bool inCall) {
    other.inCall = inCall;
    host.changed();
  }

  test('another call starting takes nothing over', () {
    watch();
    otherInCall(true);
    expect(takeOvers, 0);
  });

  test('another call going on takes nothing over', () {
    other.inCall = true;
    watch();
    otherInCall(true);
    expect(takeOvers, 0);
  });

  test('the other call ending takes over once', () {
    other.inCall = true;
    watch();
    otherInCall(false);
    expect(takeOvers, 1);
    otherInCall(false);
    expect(takeOvers, 1);
  });

  test('with no other call, a change takes nothing over', () {
    watch();
    otherInCall(false);
    expect(takeOvers, 0);
  });

  test('after watching stops, a call ending takes nothing over', () {
    other.inCall = true;
    watch()();
    otherInCall(false);
    expect(takeOvers, 0);
  });
}

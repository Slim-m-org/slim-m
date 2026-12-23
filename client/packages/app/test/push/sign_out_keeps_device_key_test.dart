// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The push keypair is device-wide, so signing one account out must not delete
/// the key every other signed-in account is still registered with.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/accounts/providers/account_services.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_platform/testing.dart';

import '../features/accounts/account_host_harness.dart';
import '../support/fake_api.dart';

/// The public key each account last sent its server.
final _registered = <String, String>{};

class _KeyHoldingPush extends PushController {
  _KeyHoldingPush(this.ref) : super(ref);

  final Ref ref;

  @override
  Future<void> register() async {
    final origin = ref.read(accountSlotProvider)?.account?.origin;
    if (origin == null || !ref.read(sessionProvider).isSignedIn) return;
    _registered[origin] = await DevicePushKeys(
      ref.read(pushKeyStoreProvider),
    ).publicKeyBase64();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(_registered.clear);
  Future<(AccountHarness, InMemoryKeyStore)> twoAccounts({
    int logoutStatus = 204,
  }) async {
    final keys = InMemoryKeyStore();
    final harness = AccountHarness(
      keys: keys,
      extraOverrides: [
        pushControllerProvider.overrideWith((ref) => _KeyHoldingPush(ref)),
        mockApiOverride(
          (request) async => request.url.path == '/auth/logout'
              ? http.Response('', logoutStatus)
              : http.Response('', 204),
        ),
      ],
    );
    await harness.seed('https://first.example', user: 'u1', active: true);
    await harness.seed('https://second.example', user: 'u2');
    await harness.boot();
    return (harness, keys);
  }

  test('signing out one of two accounts keeps the device push key', () async {
    final (harness, keys) = await twoAccounts();
    addTearDown(harness.dispose);
    await DevicePushKeys(keys).publicKeyBase64();

    final runtime = harness.host.runtimeFor('https://second.example')!;
    await signOutVia(runtime.container.read);

    expect(await keys.read(devicePushKeyHandle), isNotNull);
  });

  test('signing out the last signed-in account deletes the key', () async {
    final (harness, keys) = await twoAccounts();
    addTearDown(harness.dispose);
    await DevicePushKeys(keys).publicKeyBase64();

    for (final r in harness.host.accounts.toList()) {
      r.signedIn = false;
    }
    final runtime = harness.host.runtimeFor('https://second.example')!;
    runtime.signedIn = true;
    await signOutVia(runtime.container.read);

    expect(await keys.read(devicePushKeyHandle), isNull);
  });

  test('deleting one of two accounts keeps the device push key', () async {
    final (harness, keys) = await twoAccounts();
    addTearDown(harness.dispose);
    await DevicePushKeys(keys).publicKeyBase64();

    final runtime = harness.host.runtimeFor('https://second.example')!;
    await unregisterPushVia(runtime.container.read);

    expect(await keys.read(devicePushKeyHandle), isNotNull);
  });

  for (final (status, replaced) in [(204, false), (500, true)]) {
    test('a sign-out the server ${replaced ? 'never took' : 'took'} '
        '${replaced ? 'replaces' : 'keeps'} the key of the other', () async {
      final (harness, keys) = await twoAccounts(logoutStatus: status);
      addTearDown(harness.dispose);
      final old = await DevicePushKeys(keys).publicKeyBase64();

      // Built before the sign-out, so only being asked to makes it register again.
      harness.host
          .runtimeFor('https://first.example')!
          .container
          .read(pushControllerProvider.notifier);
      await pumpEventQueueTimes();
      _registered.clear();

      final runtime = harness.host.runtimeFor('https://second.example')!;
      await signOutVia(runtime.container.read);
      await pumpEventQueueTimes();

      // Pushes for the signed-out account are sealed to the old key.
      final now = await DevicePushKeys(keys).publicKeyBase64();
      expect(now == old, !replaced);
      expect(_registered['https://first.example'], replaced ? now : null);
    });
  }
}

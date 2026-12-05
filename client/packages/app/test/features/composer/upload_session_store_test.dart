// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The upload ledger in this device's preferences: what a run leaves open is
/// there for the next one, per account.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/composer/providers/upload_session_store.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a session one run opened is a leftover for the next', () async {
    final id = newUuidV7();
    final dying = UploadSessionLedger()
      ..persistIn(
        PreferencesUploadSessionStore(
          SharedPreferences.getInstance,
          () => 'alice',
        ),
      )
      ..opened(id);
    expect(await dying.leftovers(), isEmpty, reason: 'its own, still sending');

    final next = UploadSessionLedger()
      ..persistIn(
        PreferencesUploadSessionStore(
          SharedPreferences.getInstance,
          () => 'alice',
        ),
      );

    expect(await next.leftovers(), [id]);
  });

  test('each account keeps its own list', () async {
    var account = 'alice';
    final store = PreferencesUploadSessionStore(
      SharedPreferences.getInstance,
      () => account,
    );
    await store.write(['a1']);
    account = 'bob';
    expect(await store.read(), isEmpty);
    await store.write(['b1']);
    account = 'alice';
    expect(await store.read(), ['a1']);
  });

  test('signed out, nothing is read or kept', () async {
    final store = PreferencesUploadSessionStore(
      SharedPreferences.getInstance,
      () => null,
    );
    await store.write(['x']);
    expect(await store.read(), isEmpty);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getKeys(), isEmpty);
  });

  test('an empty list leaves no key behind', () async {
    final store = PreferencesUploadSessionStore(
      SharedPreferences.getInstance,
      () => 'alice',
    );
    await store.write(['a1']);
    await store.write([]);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.containsKey(openUploadsKey('alice')), isFalse);
  });
}

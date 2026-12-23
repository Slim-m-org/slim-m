// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Browser tabs share one local database only when they run the same worker
/// and schema, and nobody deletes it under a tab that has it open.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show tabClaimsDatabaseLock, tabOpenLock;
import 'package:slimm_data/data.dart';

/// The browser's locks as every tab sees them.
class _Browser {
  final held = <HeldLock>[];

  _Tab openTab(String id, {bool claims = true}) {
    if (claims) held.add((name: tabClaimsDatabaseLock, tab: id));
    held.add((name: tabOpenLock, tab: id));
    return _Tab(this, id);
  }

  void closeTab(String id) => held.removeWhere((lock) => lock.tab == id);
}

class _Tab implements DatabaseLocks {
  _Tab(this._browser, this._id);

  final _Browser _browser;
  final String _id;

  @override
  Future<List<HeldLock>> held() async => List.of(_browser.held);

  @override
  Future<ReleaseClaim> hold(String name) async {
    final lock = (name: name, tab: _id);
    _browser.held.add(lock);
    return () async => _browser.held.remove(lock);
  }

  @override
  Future<T> exclusive<T>(String name, Future<T> Function() body) => body();
}

DatabaseClaims _claims(
  DatabaseLocks tab, {
  String database = 'slimm',
  String version = 'worker1.36',
  bool shareable = true,
}) =>
    DatabaseClaims(tab, database, version: version, shareable: shareable);

final _refused = throwsA(isA<DatabaseInUseByOtherTab>());

void main() {
  late _Browser browser;

  setUp(() => browser = _Browser());

  test('two tabs of the same worker and schema share a database', () async {
    await _claims(browser.openTab('a')).claim();
    await _claims(browser.openTab('b')).claim();
  });

  test('another worker or another schema is refused until that tab is gone',
      () async {
    await _claims(browser.openTab('old')).claim();
    final tab = browser.openTab('new');

    await expectLater(_claims(tab, version: 'worker2.36').claim(), _refused);
    await expectLater(_claims(tab, version: 'worker1.37').claim(), _refused);

    browser.closeTab('old');
    await _claims(tab, version: 'worker2.36').claim();
  });

  test('an account in a database of its own is not refused', () async {
    await _claims(browser.openTab('old')).claim();
    final tab = browser.openTab('new');
    await _claims(tab, database: 'slimm-2', version: 'worker2.36').claim();
  });

  test('a tab from before claims existed is refused company', () async {
    browser.openTab('old', claims: false);
    final tab = browser.openTab('new');

    await expectLater(_claims(tab).claim(), _refused);
    browser.closeTab('old');
    await _claims(tab).claim();
  });

  test('a tab that only sits on the sign-in page is no obstacle', () async {
    browser.openTab('signed out');
    await _claims(browser.openTab('new')).claim();
  });

  test('without shared workers one tab has the database', () async {
    final release =
        await _claims(browser.openTab('a'), shareable: false).claim();
    final other = _claims(browser.openTab('b'), shareable: false);

    await expectLater(other.claim(), _refused);
    await release();
    await other.claim();
  });

  test('a tab with a worker of its own shares with nobody', () async {
    final release = await _claims(browser.openTab('shared')).claim();
    final own = _claims(browser.openTab('own worker'), shareable: false);
    await expectLater(own.claim(), _refused);

    await release();
    await own.claim();
    await expectLater(_claims(browser.openTab('late')).claim(), _refused);
  });

  test('a refused tab holds nothing that would refuse the others', () async {
    await _claims(browser.openTab('old')).claim();
    await expectLater(
      _claims(browser.openTab('new'), version: 'worker1.37').claim(),
      _refused,
    );
    await _claims(browser.openTab('old too')).claim();
  });

  test('a database is cleared only once no tab has it', () async {
    var cleared = 0;
    final release = await _claims(browser.openTab('a')).claim();
    final other = _claims(browser.openTab('b'));

    await expectLater(other.whileUnclaimed(() async => cleared++), _refused);
    expect(cleared, 0);

    await release();
    await other.whileUnclaimed(() async => cleared++);
    expect(cleared, 1);
  });
}

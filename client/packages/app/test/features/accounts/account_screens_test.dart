// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What each Space is told while another one is on screen.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/account_screens.dart';
import 'package:slimm_app/src/features/members/providers/presence_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/providers/viewing_reporter.dart';

import '../../support/fake_sync.dart';
import 'account_host_harness.dart';

const _a = 'https://first.example';
const _b = 'https://second.example';

class _RecordingSync extends NoopSyncController {
  _RecordingSync(super.ref);

  final elsewhere = <bool>[];

  @override
  void notifyViewing(
    Iterable<String> channelIds, {
    bool active = false,
    bool elsewhere = false,
  }) => this.elsewhere.add(elsewhere);
}

/// The caller's own profile, as a server from before stored visibility sends it too.
Override _me({String? visibility = 'online'}) => meProvider.overrideWith(
  (ref) async => api.Me(
    id: 'ann',
    username: 'ann',
    displayName: 'Ann',
    createdAt: 0,
    permissions: 0,
    presenceVisibility: visibility,
  ),
);

class _Spaces {
  _Spaces(this._h);

  final AccountHarness _h;

  ProviderContainer at(String origin) => _h.host.runtimeFor(origin)!.container;

  _RecordingSync _sync(String origin) =>
      at(origin).read(syncControllerProvider.notifier) as _RecordingSync;

  /// Everything [origin]'s server was told about where the person is.
  List<bool> told(String origin) => _sync(origin).elsewhere;

  /// What the next connection to [origin] opens with.
  bool atHello(String origin) => _sync(origin).elsewhereAtHello!();

  Future<void> show(String origin) async {
    await _h.host.switchTo(origin);
    await pumpEventQueueTimes();
  }
}

Future<_Spaces> _signedInToBoth({String? visibility = 'online'}) async {
  final h = AccountHarness(
    extraOverrides: [
      _me(visibility: visibility),
      syncControllerProvider.overrideWith(_RecordingSync.new),
    ],
  );
  addTearDown(h.dispose);
  await h.seed(_a, user: 'ann', active: true);
  await h.seed(_b, user: 'ann');
  await h.boot();
  final spaces = _Spaces(h);
  for (final origin in [_a, _b]) {
    spaces.at(origin)
      ..read(viewingReporterProvider)
      ..read(accountScreensProvider)
      ..read(meProvider);
  }
  await pumpEventQueueTimes();
  return spaces;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only the Space that is not on screen is told, and told back', () async {
    final spaces = await _signedInToBoth();
    expect(spaces.told(_a), isEmpty);
    expect(spaces.told(_b), [true], reason: 'never opened since the start');
    expect(spaces.atHello(_b), isTrue);
    expect(spaces.atHello(_a), isFalse);

    await spaces.show(_b);
    expect(spaces.told(_a), [true]);
    expect(spaces.told(_b), [true, false]);
    expect(spaces.atHello(_a), isTrue);
    expect(spaces.atHello(_b), isFalse);
  });

  test('a person who appears offline where they are gives nothing away in the '
      'others', () async {
    final spaces = await _signedInToBoth(visibility: 'hidden');
    expect(spaces.told(_b), isEmpty);
    expect(spaces.atHello(_b), isFalse);
  });

  test('a choice to appear offline takes it back at once', () async {
    final spaces = await _signedInToBoth();
    spaces.at(_a).read(presenceVisibilityDisplayProvider.notifier).state =
        api.PresenceVisibility.hidden;
    await pumpEventQueueTimes();
    expect(spaces.told(_b), [true, false]);
  });

  test('a server too old to say how the person appears counts as unknown, so '
      'nothing is said', () async {
    final spaces = await _signedInToBoth(visibility: null);
    expect(spaces.told(_b), isEmpty);
  });
}

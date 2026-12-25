// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether first-run setup is showing, and what finishing or skipping it saves.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart' show Channel, hasMessageFrom;

import '../../../permissions.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../../sync/providers/sync_status.dart';
import 'first_run_rules.dart';
import 'package:slimm_api/api.dart'
    show AppLog, LogTag, SlimmApiDiscordImport, discordClaimCodes;

/// Who invited this account, when the invite they signed up with said so.
final firstRunInviterProvider = StateProvider<String?>((ref) => null);

/// Injectable so a test can put an account on either side of the one-day window.
final firstRunClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// [offered] is whether setup is still owed on this device, for the home to offer it.
///
/// [landing] is a new member still to be taken into the conversation. That is
/// what greets them; setup waits on the home until they ask for it.
typedef FirstRunState = ({
  bool active,
  bool replay,
  bool offered,
  bool landing,
});

const _idle = (active: false, replay: false, offered: false, landing: false);

/// Where a [FirstRunState.landing] member goes, once the first sync has brought the channels.
final firstRunLandingProvider = StreamProvider.autoDispose<Channel?>((
  ref,
) async* {
  if (!ref.watch(initialSyncCompleteProvider)) return;
  final store = await ref.watch(storeProvider.future);
  yield* store.watchRailChannels().map(pickLandingChannel);
});

class FirstRunController extends StateNotifier<FirstRunState> {
  FirstRunController(this._ref) : super(_idle) {
    unawaited(_check());
  }

  final Ref _ref;
  final _checked = Completer<void>();
  String? _space;
  String? _account;

  /// Completes once the check has decided whether setup is owed, so a later
  /// overlay does not race it onto the screen.
  Future<void> get ready => _checked.future;

  Future<void> _check() async {
    try {
      final me = await _ref.read(meProvider.future);
      final prefs = await _ref.read(preferencesProvider.future);
      final store = await _ref.read(storeProvider.future);
      final space = _space = '${_ref.read(chosenServerProvider)}';
      final account = _account = me.id;
      // A trial account is not asked to set anything up until it is kept.
      final done =
          !me.trial &&
          (prefs.getBool(firstRunDoneKey(space, account)) ?? false);
      final wrote = await hasMessageFrom(store, account);
      final due = firstRunDue(
        done: done,
        accountCreatedAtMs: me.createdAt,
        hasOwnMessages: wrote,
        now: _ref.read(firstRunClockProvider)(),
      );
      // Whoever runs the Space starts on its home, where their own list is.
      final runsIt = me.heldPermissions.hasPermission(Perm.manageServer);
      final told = due && !me.trial && await _hasCopiedPeople();
      if (!mounted) return;
      state = (
        active: told,
        replay: false,
        offered: !me.trial && !done && !wrote,
        landing: due && !told && !runsIt,
      );
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.ui,
        'Could not check whether to show the welcome screen; skipping it',
        error,
        stack,
      );
    } finally {
      if (!_checked.isCompleted) _checked.complete();
    }
  }

  /// Whether old messages from Discord wait here for their writers, which the
  /// welcome step tells somebody new before they start writing as a stranger.
  Future<bool> _hasCopiedPeople() async {
    try {
      final info = await _ref.read(serverInfoProvider.future);
      final claimable =
          (info.discordLinkEnabled ?? false) ||
          (info.capabilities?.contains(discordClaimCodes) ?? false);
      if (!claimable) return false;
      final people = await _ref
          .read(apiProvider)
          .listImportedPeople(limit: 1, peopleOnly: true);
      return people.isNotEmpty;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.ui,
        'Could not ask for people copied from Discord; skipping the welcome',
        error,
        stack,
      );
      return false;
    }
  }

  /// Opens setup for the first time, so finishing or skipping it is remembered.
  void start() => state = (
    active: true,
    replay: false,
    offered: state.offered,
    landing: false,
  );

  /// Opens setup again from Settings, whatever was saved.
  void replay() => state = (
    active: true,
    replay: true,
    offered: state.offered,
    landing: false,
  );

  /// The new member is in the conversation, or went somewhere by themselves.
  void landed() => state = (
    active: state.active,
    replay: state.replay,
    offered: state.offered,
    landing: false,
  );

  /// Closes the flow for good; a replay writes nothing.
  Future<void> complete() async {
    final replay = state.replay;
    state = (
      active: false,
      replay: false,
      offered: replay && state.offered,
      landing: false,
    );
    if (replay) return;
    final space = _space;
    final account = _account;
    if (space == null || account == null) return;
    try {
      final prefs = await _ref.read(preferencesProvider.future);
      await prefs.setBool(firstRunDoneKey(space, account), true);
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.ui,
        'Could not remember that setup is done; it may show again',
        error,
        stack,
      );
    }
  }

  /// The channels, read at the moment a landing is chosen.
  Future<List<Channel>> channels() async =>
      (await _ref.read(storeProvider.future)).allChannels();
}

final firstRunControllerProvider =
    StateNotifierProvider<FirstRunController, FirstRunState>((ref) {
      // Rebuilt per account, or the next one signed in inherits the last one's verdict.
      ref.watch(sessionProvider.select((s) => s.tokens?.userId));
      return FirstRunController(ref);
    });

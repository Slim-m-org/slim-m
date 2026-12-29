// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether first-run setup or the page about old messages is showing, and what
/// finishing or skipping them saves.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart' show Channel, hasMessageFrom;

import '../../../permissions.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../../sync/providers/sync_status.dart';
import '../../move_server/providers/claim_requests.dart';
import '../../move_server/providers/old_places.dart';
import '../../settings/providers/linked_accounts.dart';
import 'first_run_rules.dart';
import '../../../providers/session_scope.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag, Me;

/// Who invited this account, when the invite they signed up with said so.
final firstRunInviterProvider = StateProvider<String?>((ref) {
  // Written while signing up, so only somebody leaving drops it.
  onPersonChange(ref, (signedIn) {
    if (!signedIn) ref.controller.state = null;
  });
  return null;
});

/// Injectable so a test can put an account on either side of the one-day window.
final firstRunClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

class FirstRunState {
  const FirstRunState({
    this.active = false,
    this.replay = false,
    this.offered = false,
    this.landing = false,
    this.oldMessages = false,
    this.hintsOldMessages = false,
  });

  /// Whether something covers the shell: the setup, or [oldMessages].
  final bool active;
  final bool replay;

  /// Whether setup is still owed on this device, for the home to offer it.
  final bool offered;

  /// A new member still to be taken into the conversation. That is what greets
  /// them; setup waits on the home until they ask for it.
  final bool landing;

  /// The one page about old messages is up, in place of the setup.
  final bool oldMessages;

  /// Somebody who was here before that page existed has not heard of it yet.
  final bool hintsOldMessages;
}

/// Where a [FirstRunState.landing] member goes, once the first sync has brought the channels.
final firstRunLandingProvider = StreamProvider.autoDispose<Channel?>((
  ref,
) async* {
  if (!ref.watch(initialSyncCompleteProvider)) return;
  final store = await ref.watch(storeProvider.future);
  yield* store.watchRailChannels().map(pickLandingChannel);
});

class FirstRunController extends StateNotifier<FirstRunState> {
  FirstRunController(this._ref) : super(const FirstRunState()) {
    unawaited(_check());
  }

  final Ref _ref;
  final _checked = Completer<void>();
  String? _space;
  String? _account;

  /// Whether the page about old messages leads into the conversation.
  var _landsAfter = false;
  var _owedOnceKept = false;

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
      final asked = OldMessagesAsk.parse(
        prefs.getString(oldMessagesKey(space, account)),
      );
      final wrote = await hasMessageFrom(store, account);
      await _decide(me, done: done, asked: asked, wrote: wrote);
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

  /// Shows what [me] is owed: the page about old messages, else the landing.
  Future<void> _decide(
    Me me, {
    required bool done,
    required OldMessagesAsk? asked,
    required bool wrote,
  }) async {
    final due = firstRunDue(
      done: done,
      accountCreatedAtMs: me.createdAt,
      hasOwnMessages: wrote,
      now: _ref.read(firstRunClockProvider)(),
    );
    // Whoever runs the Space starts on its home, where their own list is.
    final runsIt = me.heldPermissions.hasPermission(Perm.manageServer);
    final resumes = asked == OldMessagesAsk.asked;
    final waits = asked != OldMessagesAsk.answered && (due || resumes);
    final told = waits && await _hasToTell(resumes: resumes);
    final greets = (due || told) && !runsIt;
    _landsAfter = told && greets;
    _owedOnceKept = me.trial && told;
    if (!mounted) return;
    state = FirstRunState(
      active: told,
      oldMessages: told,
      offered: !me.trial && !done && (!wrote || told),
      landing: greets && !told,
    );
    if (told || resumes) {
      await _rememberOldMessages(told ? OldMessagesAsk.asked : null);
    } else if (!waits && (asked == null || me.trial)) {
      unawaited(_hintLater(isTrial: me.trial));
    }
  }

  /// Whether the page about old messages goes up. One that was up already
  /// comes back unless it is known to have nothing on it.
  Future<bool> _hasToTell({required bool resumes}) async {
    final found = await _oldMessages();
    return resumes ? found?.any ?? true : found?.owed ?? false;
  }

  /// For somebody long here, whom nothing on screen waits for.
  Future<void> _hintLater({required bool isTrial}) async {
    final owed = (await _oldMessages())?.owed ?? false;
    if (!mounted || !owed) return;
    if (isTrial) {
      _owedOnceKept = true;
    } else if (!state.active) {
      state = FirstRunState(
        offered: state.offered,
        landing: state.landing,
        hintsOldMessages: true,
      );
    }
  }

  /// Whether there is something to tell about old messages, and whether the
  /// page about them has anything on it at all; null when that cannot be known.
  Future<({bool owed, bool any})?> _oldMessages() async {
    // Listened to, since nothing on screen holds them while they are asked.
    final server = _ref.container.listen(serverInfoProvider.future, (_, _) {});
    final claims = _ref.container.listen(myClaimsProvider.future, (_, _) {});
    final links = _ref.container.listen(
      myLinkedAccountsProvider.future,
      (_, _) {},
    );
    try {
      // Until this is known, the claims answer as an older server's would.
      await server.read();
      final mine = await claims.read();
      final Iterable<Object> from =
          mine?.copiedFrom ?? mine?.claimableFrom ?? const <Object>[];
      if (mine == null || from.isEmpty) return (owed: false, any: false);
      final places = myOldPlaces(
        mine,
        await links.read(),
        isAsking: false,
        isLinkable: (_) => true,
      );
      return (owed: owesOldMessages(mine, places), any: places.isNotEmpty);
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.ui,
        'Could not ask for old messages; not telling of them',
        error,
        stack,
      );
      return null;
    } finally {
      server.close();
      claims.close();
      links.close();
    }
  }

  /// Opens the page about old messages, also for somebody long here.
  Future<void> askOldMessages() async {
    _landsAfter = false;
    state = FirstRunState(
      active: true,
      oldMessages: true,
      offered: state.offered,
    );
    await _rememberOldMessages(OldMessagesAsk.asked);
  }

  /// Leaves the page about old messages, or its hint, for good.
  Future<void> answerOldMessages() async {
    state = FirstRunState(
      offered: state.offered,
      landing: state.oldMessages && _landsAfter,
    );
    _landsAfter = false;
    await _rememberOldMessages(OldMessagesAsk.answered);
  }

  /// The trial account has a password now, so what it skipped is owed again.
  /// Old messages come before the setup.
  void kept() {
    if (!_owedOnceKept) {
      start();
      return;
    }
    state = const FirstRunState(active: true, oldMessages: true, offered: true);
    unawaited(_rememberOldMessages(OldMessagesAsk.asked));
  }

  Future<void> _rememberOldMessages(OldMessagesAsk? ask) async {
    final space = _space;
    final account = _account;
    if (space == null || account == null) return;
    final key = oldMessagesKey(space, account);
    try {
      final prefs = await _ref.read(preferencesProvider.future);
      await (ask == null ? prefs.remove(key) : prefs.setString(key, ask.name));
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.ui,
        'Could not remember the question about old messages; it may show again',
        error,
        stack,
      );
    }
  }

  /// Opens setup for the first time, so finishing or skipping it is remembered.
  void start() => state = FirstRunState(active: true, offered: state.offered);

  /// Opens setup again from Settings, whatever was saved.
  void replay() =>
      state = FirstRunState(active: true, replay: true, offered: state.offered);

  /// The new member is in the conversation, or went somewhere by themselves.
  void landed() => state = FirstRunState(
    active: state.active,
    replay: state.replay,
    offered: state.offered,
    oldMessages: state.oldMessages,
    hintsOldMessages: state.hintsOldMessages,
  );

  /// Closes the flow for good; a replay writes nothing.
  Future<void> complete() async {
    final replay = state.replay;
    state = FirstRunState(offered: replay && state.offered);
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

/// Whether a link that comes back belongs on the page about old
/// messages, which may not be up yet right after a start.
bool oldMessagesPageWaits(T Function<T>(ProviderListenable<T>) read) {
  final prefs = read(preferencesProvider).valueOrNull;
  final account = read(sessionProvider).tokens?.userId;
  if (prefs == null || account == null) return false;
  final key = oldMessagesKey('${read(chosenServerProvider)}', account);
  return OldMessagesAsk.parse(prefs.getString(key)) == OldMessagesAsk.asked;
}

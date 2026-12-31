// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a Space's new owner still has to do, and whether the whole setup is open.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';
import '../../../providers/server_info.dart';
import '../../settings/providers/settings_actions.dart';
import '../../../space_starting_values.dart';
import '../../auth/providers/claim_token.dart';
import '../../first_run/providers/first_run_controller.dart';
import '../../host/providers/host.dart';
import '../../members/providers/member_presence.dart';
import '../../move_server/providers/host_move.dart';
import '../../move_server/providers/import_offer.dart' show isNewSpace;
import '../../move_server/providers/move_server_news.dart';
import '../../move_server/providers/move_step.dart';
import '../../../providers/live_events.dart';

/// The server's report on this machine and the setup state, `GET /space/setup`.
final spaceSetupProvider = FutureProvider.autoDispose<api.SpaceSetup>(
  (ref) => rereadFailedOnLive(ref).watch(apiProvider).spaceSetup(),
);

/// [active] is the whole setup, step by step, which opens only when asked for.
///
/// [owed] is the claiming admin's short list on the home, until they put it
/// away. [questions] are asked first, one page each, for as long as they stand.
typedef AdminSetupState = ({
  bool active,
  bool owed,
  List<SetupQuestion> questions,
  int answered,
});

/// What a new owner is asked before they are in, in this order.
enum SetupQuestion { name, from, purpose }

const _idle = (
  active: false,
  owed: false,
  questions: <SetupQuestion>[],
  answered: 0,
);

extension SetupQuestions on AdminSetupState {
  /// The one on screen now, or null once all are answered or passed on.
  SetupQuestion? get asking => questions.elementAtOrNull(answered);
}

const _namingSkippedPrefix = 'slimm.space_naming_skipped.';
const _fromAskedPrefix = 'slimm.space_from_asked.';
const _purposeAskedPrefix = 'slimm.space_purpose_asked.';

class AdminSetupController extends StateNotifier<AdminSetupState> {
  AdminSetupController(this._ref) : super(_idle) {
    unawaited(_check());
  }

  final Ref _ref;

  /// Where the group is by the link the owner came with.
  MoveWay? _said;

  String _skippedKey(SetupQuestion question) {
    final prefix = switch (question) {
      SetupQuestion.name => _namingSkippedPrefix,
      SetupQuestion.from => _fromAskedPrefix,
      SetupQuestion.purpose => _purposeAskedPrefix,
    };
    return '$prefix${_ref.read(chosenServerProvider)}';
  }

  /// Asked only of an admin, so a member never makes the call; the server
  /// answers `owed` for the claiming admin alone, until they finish it.
  Future<void> _check() async {
    try {
      final me = await _ref.read(meProvider.future);
      if (!me.heldPermissions.hasPermission(Perm.manageServer)) return;
      await _ref.read(firstRunControllerProvider.notifier).ready;
      final setup = await _ref.read(spaceSetupProvider.future);
      if (!mounted || !setup.owed) return;
      _set(owed: true);
      if (await _copies()) return;
      final questions = [
        if (!await _named()) SetupQuestion.name,
        if (await _fromOpen()) SetupQuestion.from,
        if (await _purposeOpen()) SetupQuestion.purpose,
      ];
      if (!mounted || !state.owed) return;
      // With the question after the name, so that the page it opens waits for it too.
      _set(questions: questions);
      if (_said case final way?) _bring(way);
    } catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'Could not check whether to offer the admin setup; skipping it',
        error,
        stack,
      );
    }
  }

  /// Known before a question goes up, so that none flashes over a copy, or
  /// comes before one that is still to begin: a copy brings its own answers.
  Future<bool> _copies() async {
    final overview = await _overview();
    if (overview != null &&
        (hasImport(overview) || (overview.hostMove?.isExpected ?? false))) {
      return true;
    }
    final move = (await _answerOf(hostProvider, hostProvider.future))?.move;
    return move != null && move.state != api.HostMoveState.refused;
  }

  Future<api.DiscordImportOverview?> _overview() => _answerOf(
    latestImportOverviewProvider,
    latestImportOverviewProvider.future,
  );

  /// Whether the Space has a name of its own, or its admin passed on giving one.
  Future<bool> _named() async {
    final info = await _ref.read(serverInfoProvider.future);
    if (info.displayName != unnamedSpace) return true;
    return _skipped(SetupQuestion.name);
  }

  /// Whether to ask where the group is now: only the owner, alone in a Space nothing was copied into, and never when
  /// the link they came with said it already.
  Future<bool> _fromOpen() async {
    if (!_ref.read(roleLadderProvider).isOwner) return false;
    if (await _skipped(SetupQuestion.from)) return false;
    final info = await _ref.read(serverInfoProvider.future);
    final host = await _answerOf(hostProvider, hostProvider.future);
    final canImport =
        info.capabilities?.contains(api.discordClaimCodes) ?? false;
    if (!canImport && !(host?.isBotOffered ?? false)) return false;
    if (host?.move != null || host?.ask != null) return false;
    if (!isNewSpace(await _ref.read(membersProvider.future))) return false;
    if ((await _overview())?.import != null) return false;
    _said = _waySaid(host);
    if (_said == null) return true;
    unawaited(_passed(SetupQuestion.from, isAsked: false));
    return false;
  }

  /// Keeps [provider] alive until it answered, since nothing else may watch it yet.
  Future<T> _answerOf<T>(
    ProviderListenable<Object?> provider,
    ProviderListenable<Future<T>> answer,
  ) async {
    final held = _ref.listen(provider, (_, _) {});
    try {
      return await _ref.read(answer);
    } finally {
      held.close();
    }
  }

  /// Reads the link once, so that a later sign-in does not go by it.
  MoveWay? _waySaid(api.Host? host) {
    final said = _ref.read(groupComesFromProvider.notifier);
    final way = switch (said.state) {
      'discord' when host?.isBotOffered ?? false => MoveWay.host,
      'discord' => MoveWay.ownBot,
      'slack' => MoveWay.slack,
      _ => null,
    };
    said.state = null;
    return way;
  }

  void _bring(MoveWay way) {
    _ref.read(moveWayPickProvider.notifier).state = way;
    _ref.read(moveServerWantedProvider.notifier).state = true;
  }

  /// Opens the page for moving a group here at the steps for [way]; the other questions wait behind it.
  Future<void> bringFrom(MoveWay way) {
    _bring(way);
    return _passed(SetupQuestion.from);
  }

  /// Starts with an empty Space, or decides later, which the list on the home still offers.
  Future<void> skipFrom() => _passed(SetupQuestion.from);

  /// Whether to ask what the Space is for: only while its owner is alone in it, so a running Space is never asked.
  Future<bool> _purposeOpen() async {
    final info = await _ref.read(serverInfoProvider.future);
    // Null from a server without the switch, false once somebody has set it.
    if (info.soundboardEnabled != true) return false;
    if (await _skipped(SetupQuestion.purpose)) return false;
    return isNewSpace(await _ref.read(membersProvider.future));
  }

  Future<bool> _skipped(SetupQuestion question) async {
    final prefs = await _ref.read(preferencesProvider.future);
    return prefs.getBool(_skippedKey(question)) ?? false;
  }

  /// Saves the Space's [name] and moves on; a refusal throws and leaves the page open.
  Future<void> nameSpace(String name) async {
    await _ref
        .read(settingsActionsProvider)
        .setSpaceSettings(api.SpaceSettingsUpdate(name: name));
    _ref.invalidate(serverInfoProvider);
    _next();
  }

  /// Sets what a Space for [purpose] starts with; a refusal throws and leaves the page open.
  Future<void> choosePurpose(SpacePurpose purpose) async {
    if (startingValues(purpose) case final update?) {
      await _ref.read(settingsActionsProvider).setSpaceSettings(update);
      _ref.invalidate(serverInfoProvider);
    }
    await _passed(SetupQuestion.purpose);
  }

  /// Moves on without a name, and does not ask for one again on this device.
  Future<void> skipNaming() => _passed(SetupQuestion.name);

  /// Leaves every setting as it is, and does not ask again on this device.
  Future<void> skipPurpose() => _passed(SetupQuestion.purpose);

  /// Remembers on this device that [question] was dealt with, and shows the next.
  Future<void> _passed(SetupQuestion question, {bool isAsked = true}) async {
    if (isAsked) _next();
    try {
      final prefs = await _ref.read(preferencesProvider.future);
      await prefs.setBool(_skippedKey(question), true);
    } catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'Could not remember that a setup question was skipped',
        error,
        stack,
      );
    }
  }

  void _next() => _set(answered: state.answered + 1);

  void _set({
    bool? active,
    bool? owed,
    List<SetupQuestion>? questions,
    int? answered,
  }) {
    if (!mounted) return;
    state = (
      active: active ?? state.active,
      owed: owed ?? state.owed,
      questions: questions ?? state.questions,
      answered: answered ?? state.answered,
    );
  }

  /// Opens the whole setup, from the list or from Settings.
  void open() => _set(active: true, questions: const []);

  /// Closes the whole setup. Its steps saved as they went, and the list stays.
  void close() => _set(active: false, questions: const []);

  /// Puts the list away on every device; a refusal throws and leaves it.
  Future<void> putAway() async {
    await _ref.read(apiProvider).completeSpaceSetup();
    _ref.invalidate(spaceSetupProvider);
    _set(owed: false, questions: const []);
  }
}

final adminSetupControllerProvider =
    StateNotifierProvider<AdminSetupController, AdminSetupState>((ref) {
      // Rebuilt per account, or the next one signed in inherits the last one's overlay.
      followSession(ref);
      return AdminSetupController(ref);
    });

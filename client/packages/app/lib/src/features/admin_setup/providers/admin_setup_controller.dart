// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a Space's new owner still has to do, and whether the whole setup is open.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../permissions.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../settings/providers/settings_actions.dart';
import '../../../space_starting_values.dart';
import '../../first_run/providers/first_run_controller.dart';
import '../../members/providers/member_presence.dart';
import '../../move_server/providers/import_offer.dart' show isNewSpace;
import '../../settings/providers/space_settings.dart';

/// The server's report on this machine and the setup state, `GET /space/setup`.
final spaceSetupProvider = FutureProvider.autoDispose<api.SpaceSetup>(
  (ref) => ref.watch(apiProvider).spaceSetup(),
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
enum SetupQuestion { name, purpose }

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
const _purposeSkippedPrefix = 'slimm.space_purpose_skipped.';

class AdminSetupController extends StateNotifier<AdminSetupState> {
  AdminSetupController(this._ref) : super(_idle) {
    unawaited(_check());
  }

  final Ref _ref;

  String _skippedKey(SetupQuestion question) {
    final prefix = switch (question) {
      SetupQuestion.name => _namingSkippedPrefix,
      SetupQuestion.purpose => _purposeSkippedPrefix,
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
      final questions = [
        if (!await _named()) SetupQuestion.name,
        if (await _purposeOpen()) SetupQuestion.purpose,
      ];
      if (mounted && state.owed) _set(questions: questions);
    } catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'Could not check whether to offer the admin setup; skipping it',
        error,
        stack,
      );
    }
  }

  /// Whether the Space has a name of its own, or its admin passed on giving one.
  Future<bool> _named() async {
    final info = await _ref.read(serverInfoProvider.future);
    if (info.displayName != unnamedSpace) return true;
    return _skipped(SetupQuestion.name);
  }

  /// Whether to ask what the Space is for: only while its owner is alone in it, so a running Space is never asked.
  Future<bool> _purposeOpen() async {
    final info = await _ref.read(serverInfoProvider.future);
    if (!info.supportsSpacePurpose) return false;
    if (await _skipped(SetupQuestion.purpose)) return false;
    final settings = await _ref.read(spaceSettingsProvider.future);
    if (settings.purpose != null) return false;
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

  /// Saves what the Space is for with the settings that start from it; a refusal throws and leaves the page open.
  Future<void> choosePurpose(api.SpacePurpose purpose) async {
    final settings = await _ref.read(spaceSettingsProvider.future);
    await _ref
        .read(settingsActionsProvider)
        .setSpaceSettings(
          startingUpdate(
            purpose,
            values: startingDifferences(settings, purpose),
          ),
        );
    _ref.invalidate(serverInfoProvider);
    _next();
  }

  /// Moves on without a name, and does not ask for one again on this device.
  Future<void> skipNaming() => _skip(SetupQuestion.name);

  /// Leaves every setting as it is, and does not ask again on this device.
  Future<void> skipPurpose() => _skip(SetupQuestion.purpose);

  Future<void> _skip(SetupQuestion question) async {
    _next();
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
      ref.watch(sessionProvider.select((s) => s.tokens?.userId));
      return AdminSetupController(ref);
    });

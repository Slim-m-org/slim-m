// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a Space's new owner still has to do, and whether the whole setup is open.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../permissions.dart';
import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';
import '../../../providers/server_info.dart';
import '../../settings/providers/settings_actions.dart';
import '../../first_run/providers/first_run_controller.dart';

/// The server's report on this machine and the setup state, `GET /space/setup`.
final spaceSetupProvider = FutureProvider.autoDispose<api.SpaceSetup>(
  (ref) => ref.watch(apiProvider).spaceSetup(),
);

/// [active] is the whole setup, step by step, which opens only when asked for.
///
/// [owed] is the claiming admin's short list on the home, until they put it
/// away. [naming] asks them for the Space's name first, while it has none.
typedef AdminSetupState = ({bool active, bool owed, bool naming});

const _idle = (active: false, owed: false, naming: false);

const _namingSkippedPrefix = 'slimm.space_naming_skipped.';

class AdminSetupController extends StateNotifier<AdminSetupState> {
  AdminSetupController(this._ref) : super(_idle) {
    unawaited(_check());
  }

  final Ref _ref;

  String get _skippedKey =>
      '$_namingSkippedPrefix${_ref.read(chosenServerProvider)}';

  /// Asked only of an admin, so a member never makes the call; the server
  /// answers `owed` for the claiming admin alone, until they finish it.
  Future<void> _check() async {
    try {
      final me = await _ref.read(meProvider.future);
      if (!me.heldPermissions.hasPermission(Perm.manageServer)) return;
      await _ref.read(firstRunControllerProvider.notifier).ready;
      final setup = await _ref.read(spaceSetupProvider.future);
      if (!mounted || !setup.owed) return;
      state = (active: state.active, owed: true, naming: false);
      final named = await _named();
      if (mounted && state.owed) {
        state = (active: state.active, owed: true, naming: !named);
      }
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
    final prefs = await _ref.read(preferencesProvider.future);
    return prefs.getBool(_skippedKey) ?? false;
  }

  /// Saves the Space's [name] and moves on; a refusal throws and leaves the page open.
  Future<void> nameSpace(String name) async {
    await _ref
        .read(settingsActionsProvider)
        .setSpaceSettings(api.SpaceSettingsUpdate(name: name));
    _ref.invalidate(serverInfoProvider);
    _doneNaming();
  }

  /// Moves on without a name, and does not ask for one again on this device.
  Future<void> skipNaming() async {
    _doneNaming();
    try {
      final prefs = await _ref.read(preferencesProvider.future);
      await prefs.setBool(_skippedKey, true);
    } catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'Could not remember that naming the Space was skipped',
        error,
        stack,
      );
    }
  }

  void _doneNaming() {
    if (!mounted) return;
    state = (active: state.active, owed: state.owed, naming: false);
  }

  /// Opens the whole setup, from the list or from Settings.
  void open() => state = (active: true, owed: state.owed, naming: false);

  /// Closes the whole setup. Its steps saved as they went, and the list stays.
  void close() => state = (active: false, owed: state.owed, naming: false);

  /// Puts the list away on every device; a refusal throws and leaves it.
  Future<void> putAway() async {
    await _ref.read(apiProvider).completeSpaceSetup();
    _ref.invalidate(spaceSetupProvider);
    if (mounted) state = (active: state.active, owed: false, naming: false);
  }
}

final adminSetupControllerProvider =
    StateNotifierProvider<AdminSetupController, AdminSetupState>((ref) {
      // Rebuilt per account, or the next one signed in inherits the last one's overlay.
      followSession(ref);
      return AdminSetupController(ref);
    });

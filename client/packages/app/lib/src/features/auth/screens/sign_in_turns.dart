// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The moments the one sign-in form turns into another, and what each takes
/// with it (decisions 0130 and 0175).
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart';

import '../../members/providers/profile_copy_controller.dart';
import '../widgets/sign_in_error.dart';
import 'sign_in_address_memory.dart';
import 'sign_in_cursor.dart';
import 'sign_in_fault.dart';
import 'sign_in_join_as.dart';
import 'sign_in_mode.dart';
import 'sign_in_server_probe.dart';
import 'sign_in_wording.dart';

/// The screen's side of [SignInTurns]: closures and the form's own fields.
class SignInTurnsHost {
  const SignInTurnsHost({
    required this.mounted,
    required this.update,
    required this.address,
    required this.username,
    required this.password,
    required this.sources,
    required this.onAccountStep,
    required this.probed,
    required this.probeFailed,
    required this.checkServer,
    required this.recover,
  });

  final bool Function() mounted;

  /// Runs a state change inside the screen's `setState`.
  final void Function(VoidCallback change) update;

  /// The text in the address field.
  final String Function() address;
  final TextEditingController username;
  final TextEditingController password;
  final List<ProfileSource> Function() sources;

  /// Whether the full account step is the one open.
  final bool Function() onAccountStep;
  final bool Function() probed;
  final bool Function() probeFailed;
  final Future<void> Function() checkServer;

  /// Opens the reset-code window.
  final Future<void> Function() recover;
}

class SignInTurns {
  SignInTurns(
    this._host, {
    required this.mode,
    required this.fault,
    required this.join,
    required this.memory,
    required this.cursor,
  });

  final SignInTurnsHost _host;
  final SignInMode mode;
  final SignInFault fault;
  final JoinAs join;
  final SignInAddressMemory memory;
  final SignInCursor cursor;

  Uri? get _target => probeTarget(_host.address());

  /// Looked at after every change that can open the create step.
  void settleJoin() {
    if (mode.creating && _host.onAccountStep()) join.settle(_host.sources());
  }

  /// Looks the first-contact mark up for an address the form is not titled for.
  Future<void> readMet() async {
    final target = _target;
    if (target == null) return;
    final met = await memory.lookUp(
      target,
      () => _host.mounted() ? _target : null,
    );
    if (met == null || !_host.mounted()) return;
    _host.update(() => mode.met = met);
  }

  /// An address typed here may have been met only by this attempt.
  void _noteMet() => mode.met = memory.afterAttempt(_target, before: mode.met);

  void unknownName(String username) {
    _noteMet();
    if (mode.closedToNewNames) {
      _host.update(() {
        fault.show((
          SignInErrorField.username,
          unknownNameOnInviteOnlySpace(username),
        ));
        mode.offerWayOn();
      });
      return;
    }
    final first = mode.firstContact;
    _host.update(() {
      mode.createUnknown(username);
      join.pickNobody();
    });
    if (first) cursor.toEmptiedPassword();
    // Creating waits on the server, so a failed answer is worth asking again.
    if (!_host.probed()) unawaited(_host.checkServer());
  }

  /// A sign-in or a registration failed, and [explained] is how that reads.
  void failed(
    Object error,
    (SignInErrorField, String) explained, {
    required String username,
    required bool accountFound,
  }) {
    final refused = error is UnauthorizedException;
    final taken = error is ConflictException && mode.creating;
    if (refused || taken) _noteMet();
    // "Sign in instead" would send them off with another Space's password.
    final otherName = taken && mode.firstContact;
    _host.update(() {
      fault.show(
        otherName
            ? (SignInErrorField.username, takenNameOn(username, mode.space))
            : explained,
        fromSignIn: true,
      );
      if (refused) {
        mode.offerWayOn(takenName: accountFound ? username : null);
      }
    });
    if (otherName) cursor.username.requestFocus();
  }

  Future<void> toggle() async {
    await readMet();
    if (!_host.mounted()) return;
    _host.update(() {
      mode.toggle();
      fault.clear();
      settleJoin();
    });
    if (mode.creating && _host.probeFailed()) unawaited(_host.checkServer());
  }

  void createFromWayOn() {
    final typed = _host.username.text.trim();
    _host.update(() {
      fault.clear();
      fault.show(mode.createFromWayOn(typed));
      settleJoin();
    });
    cursor.afterWayOn(
      nameNeeded: typed.isEmpty || fault.field == SignInErrorField.username,
    );
    if (_host.probeFailed()) unawaited(_host.checkServer());
  }

  /// At a Space never signed in to, a forgotten password is likely another Space's.
  Future<void> forgotPassword() async {
    await readMet();
    if (!_host.mounted()) return;
    _host.update(mode.offerWayOn);
    if (!mode.wayOn) await _host.recover();
  }

  /// A reset just set [password] for the Space at [target].
  void passwordReset(String password, Uri? target) {
    mode.recovered();
    fault.clear();
    _host.password.text = password;
    memory.filled(password, target);
  }
}

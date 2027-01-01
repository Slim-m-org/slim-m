// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sign-in form's invite step: checking a code, and taking apart a pasted link.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart';

import '../../../invite_link.dart';
import '../../../server_address_reduction.dart';
import 'sign_in_join_steps.dart';
import 'sign_in_server_probe.dart';

/// The screen's side of [SignInInviteSteps]: closures and the two fields it writes.
class SignInInviteHost {
  const SignInInviteHost({
    required this.mounted,
    required this.invite,
    required this.server,
    required this.submittableAddress,
    required this.whileBusy,
    required this.probeApi,
    required this.checked,
    required this.serverRetyped,
    required this.checkServer,
    required this.answered,
    required this.edited,
  });

  final bool Function() mounted;
  final HeldInvite invite;
  final TextEditingController server;

  /// The typed address when it can be submitted; otherwise shows why not.
  final Uri? Function() submittableAddress;
  final Future<void> Function(Future<void> Function() work) whileBusy;
  final SlimmApi Function(Uri server) probeApi;

  /// The code was looked at; non-null is why it cannot be used.
  final void Function(String? problem) checked;
  final void Function() serverRetyped;
  final Future<void> Function() checkServer;
  final bool Function() answered;
  final void Function() edited;
}

class SignInInviteSteps {
  SignInInviteSteps(this._host);

  final SignInInviteHost _host;

  /// What the invite field held before the edit being handled.
  String _before = '';

  /// Checks the code on the server in the field before any account field opens.
  Future<void> check() async {
    // A link typed by hand is only known to be whole now.
    if (_absorbLink()) return;
    final address = _host.submittableAddress();
    if (address == null) return;
    final target = reduceServerAddress(address);
    await _host.whileBusy(() async {
      final problem = await _host.invite.check(_host.probeApi(target), target);
      if (_host.mounted()) _host.checked(problem);
    });
  }

  void onEdited(String text) {
    final typing = isTypingLink(_before, text);
    _before = text;
    if (!typing) _absorbLink();
    _host.edited();
  }

  /// A whole invite link fills both fields, as it does in the invite dialog;
  /// the server it names is probed like a typed one. True when that is another
  /// server than the form's, whose check then runs from here.
  bool _absorbLink() {
    final link = parseInviteLink(_host.invite.controller.text);
    if (link == null) return false;
    _before = _host.invite.controller.text = link.code;
    final linked = probeTarget(link.server.toString());
    if (linked == null || linked == probeTarget(_host.server.text)) {
      return false;
    }
    _host.server.text = link.server.toString();
    _host.invite.linkTo(linked);
    _host.serverRetyped();
    unawaited(_checkLinked());
    return true;
  }

  /// The link's own Space answers first, then its code is checked there.
  Future<void> _checkLinked() async {
    await _host.checkServer();
    if (_host.mounted() && _host.answered()) await check();
  }
}

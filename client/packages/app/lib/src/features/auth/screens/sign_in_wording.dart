// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the one sign-in form calls itself at each point, and the notice that
/// opens its create step (decision 0130).
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/server_notice.dart';

/// [firstContact] is a Space this install has not signed in to before, where
/// the person may as easily be new as returning.
String signInTitle({required bool creating, required bool firstContact}) =>
    creating
    ? 'Create an account'
    : firstContact
    ? 'Sign in or create an account'
    : 'Welcome back';

String signInAction({required bool creating, required bool firstContact}) =>
    creating
    ? 'Create account'
    : firstContact
    ? 'Continue'
    : 'Sign in';

/// Whether the form starts on creating: nobody can have an account on an
/// unclaimed Space, and a server too old to say who exists is told by an invite.
bool opensOnCreating(Version? version, {required bool invited}) =>
    version != null &&
    !version.readOnly &&
    (version.claimed == false || (invited && !version.usernameCheck));

/// Says the typed name has no account before one is made, which is where a
/// misremembered username gets caught.
class NoAccountNotice extends StatelessWidget {
  const NoAccountNotice({super.key, required this.username, this.space});

  final String username;

  /// The Space's own name, when it has said it.
  final String? space;

  @override
  Widget build(BuildContext context) => ServerNotice(
    icon: AppIcons.info,
    message:
        'No account named $username on ${space ?? 'this Space'}. '
        'Check the spelling, or create it here.',
  );
}

/// Tells somebody with an invite that this form makes their account as well;
/// it asks for a password, and they may take that for the one they have elsewhere.
class NewHereNotice extends StatelessWidget {
  const NewHereNotice({super.key});

  @override
  Widget build(BuildContext context) => const ServerNotice(
    icon: AppIcons.info,
    message:
        'New here? Choose a username and a new password. '
        'The account is for this Space only.',
  );
}

/// The username field's answer to a name an invite-only Space has no account for.
String unknownNameOnInviteOnlySpace(String username) =>
    'No account named $username. Check the spelling.';

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the one sign-in form calls itself at each point, and the notice that
/// opens its create step (decision 0130).
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/server_notice.dart';

/// What a sentence calls a Space that has not said its name.
const unnamedSpace = 'this Space';

const ownAccountLine = 'Each Space needs its own account.';
const otherSpaceAccountLine =
    "An account from another Space doesn't work here.";

/// The full-width way to a new account: [joinAs] names the person as another
/// Space on this device knows them.
String createAccountLabel({required bool needsInvite, String? joinAs}) =>
    needsInvite
    ? 'Join with an invite'
    : joinAs != null
    ? 'Join as $joinAs'
    : 'Create an account';

/// The username field's answer to a name whose password was just refused.
String takenNameOn(String username, String space) =>
    '$username is taken on $space. Pick another name.';

/// Whether the form starts on creating: nobody can have an account on an
/// unclaimed Space, and an invite is for somebody new (decision 0130).
bool opensOnCreating(Version? version, {required bool invited}) =>
    version != null &&
    !version.readOnly &&
    (version.claimed == false || invited);

/// Says the typed name has no account before one is made, which is where a
/// misremembered username gets caught.
class NoAccountNotice extends StatelessWidget {
  const NoAccountNotice({
    super.key,
    required this.username,
    this.space,
    this.choosePassword = false,
  });

  final String username;

  /// What the Space is called, when it has said it.
  final String? space;

  /// Whether the password was emptied, so the line has to ask for one.
  final bool choosePassword;

  @override
  Widget build(BuildContext context) => ServerNotice(
    icon: AppIcons.info,
    message:
        'No account named $username on ${space ?? unnamedSpace}. '
        '${choosePassword ? _choose : 'Check the spelling, or create it here.'}',
  );
}

const _choose = 'Check the spelling, or choose a password to create it.';

/// The username field's answer to a name an invite-only Space has no account for.
String unknownNameOnInviteOnlySpace(String username) =>
    'No account named $username. Check the spelling.';

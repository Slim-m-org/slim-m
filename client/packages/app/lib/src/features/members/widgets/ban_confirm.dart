// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one question asked before a member is banned, from their card or from
/// a report about them.
library;

import 'package:flutter/widgets.dart';

import '../../../widgets/confirm_dialog.dart';

/// The reason typed, empty for none, or null when the ban was not confirmed.
Future<String?> confirmBan(BuildContext context, String name) =>
    confirmDangerousActionWithReason(
      context,
      title: 'Ban $name from this Space?',
      // "cannot sign in again" is about this account, not this person.
      message:
          'They will be signed out and cannot sign in again, and any '
          'invites they handed out stop working. They lose their private '
          'threads. Everything they wrote stays, '
          'still shown as theirs. You can let them back in later. '
          'This does not stop them making a new account and rejoining, '
          'especially if this Space is open to anyone with a link.',
      confirmLabel: 'Ban',
      fieldNote: 'Others who can ban, and bots, can read this reason.',
    );

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sheet personal settings' own header opens: renaming the caller's
/// display name. `PATCH /me` (`SlimmApi.updateMe`).
///
/// The character rule (no control or text-direction characters) is not
/// re-checked client-side, deliberately. `validate_label`
/// (`crates/slimm-server/src/http/auth.rs`) exists because a name that can
/// spoof how it renders is a safety problem, and a client-side sanitiser
/// that silently stripped those characters would launder exactly the input
/// that check exists to refuse. A rejection is shown honestly instead.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../widgets/name_sheet.dart';
import '../providers/member_actions.dart';

Future<void> showEditDisplayNameSheet(
  BuildContext context,
  String current,
) => showNameSheet(
  context,
  title: 'Edit display name',
  fieldLabel: 'Display name',
  placeholder: 'Display name',
  maxChars: api.InputLimits.name,
  initial: current,
  whatFailed: 'save your name',
  onSave: (container, name) async {
    await container.read(memberActionsProvider).updateMe(displayName: name);
    // updateMe returns a UserProfile, not the Me shape meProvider holds, so refetch rather than merge.
    container.invalidate(meProvider);
  },
);

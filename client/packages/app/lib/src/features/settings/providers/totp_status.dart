// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether two-factor authentication is on for the signed-in member.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import 'settings_actions.dart';

final totpStatusProvider = FutureProvider.autoDispose<api.TotpStatus>(
  (ref) => ref.watch(settingsActionsProvider).totpStatus(),
);

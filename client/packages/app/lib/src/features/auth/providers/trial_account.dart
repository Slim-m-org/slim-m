// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Turning a trial account into a kept one.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';

/// Sets [password] on the trial account; returns the server's refusal, or null once it is kept.
Future<String?> keepTrialAccount(
  ProviderContainer container,
  String password,
) async {
  try {
    await container.read(apiProvider).keepTrialAccount(password);
    container.invalidate(meProvider);
    return null;
  } on api.ApiException catch (e, stack) {
    api.reportFailure(api.LogTag.auth, 'keep the trial account', e, stack);
    return e.message;
  }
}

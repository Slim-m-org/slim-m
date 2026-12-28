// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Turning a trial account into a kept one.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../providers/providers.dart';
import '../../first_run/providers/first_run_controller.dart';

/// Sets [password] on the trial account and opens the setup a trial skipped; returns the server's refusal, or null once it is kept.
Future<String?> keepTrialAccount(
  ProviderContainer container,
  String password,
) async {
  try {
    await container.read(apiProvider).keepTrialAccount(password);
    container.invalidate(meProvider);
    container.read(firstRunControllerProvider.notifier).start();
    return null;
  } on api.BadRequestException catch (e, stack) {
    api.reportFailure(api.LogTag.auth, 'keep the trial account', e, stack);
    return sentenceCase(e.message);
  } on api.ApiException catch (e, stack) {
    return reportFailureSentence(
      api.LogTag.auth,
      'keep the trial account',
      e,
      stack,
    );
  }
}

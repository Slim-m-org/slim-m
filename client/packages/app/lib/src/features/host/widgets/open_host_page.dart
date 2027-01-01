// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The way to the host's page about this Space, which opens in the browser for
/// whoever knows the owner's password. Never offered by the phone apps.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../external_link.dart';
import '../../auth/widgets/reauth_sheet.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../../settings/providers/settings_actions.dart';
import '../providers/host.dart';
import '../providers/host_words.dart';

/// Throws the [api.ApiException] when the server does not say what it needs.
Future<void> openHostPage(BuildContext context, WidgetRef ref) async {
  final host = ref.read(hostProvider.notifier);
  final launcher = ref.read(externalUrlLauncherProvider);
  final secondStep = await ref.read(settingsActionsProvider).totpStatus();
  if (!context.mounted) return;
  final hasSecondStep = secondStep.enabled;
  await showReauthSheet(
    context,
    title: 'Plan and closing',
    description: hasSecondStep
        ? 'Your password and a code open the page in your browser.'
        : 'Your password opens the page in your browser.',
    submitLabel: 'Open the page',
    askForCode: hasSecondStep,
    onSubmit: (password, code) async {
      try {
        final page = await host.openPage(password: password, code: code);
        await openExternalHttpUrl(page.url, launcher: launcher);
        return null;
      } on api.ApiException catch (error, stack) {
        const whatFailed = 'open the page';
        return switch (error) {
          api.ConflictException() ||
          api.UnavailableException() => hostFailure(whatFailed, error, stack),
          _ => reauthFailure(error, whatFailed, askedForCode: hasSecondStep),
        };
      }
    },
  );
}

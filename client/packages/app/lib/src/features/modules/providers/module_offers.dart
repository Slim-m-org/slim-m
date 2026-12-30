// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one step that reads again what this viewer may use from modules: their
/// commands, apps, panels and code runners.
///
/// A role change, a reconnect, the server's `space_settings.changed` (which a module change sends)
/// and this device's own admin screens all come here.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../composer/providers/slash_command.dart';
import 'app_launch.dart';
import 'code_block_runner.dart';
import 'module_panels.dart';

void refreshModuleOffers(ProviderContainer container) {
  for (final list in <ProviderBase<Object?>>[
    slashCommandProvider,
    appLaunchProvider,
    modulePanelsProvider,
    codeBlockRunnerProvider,
  ]) {
    // Invalidating a list nothing watches would mount and fetch it.
    if (container.exists(list)) container.invalidate(list);
  }
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A module's page on a screen of its own, for a direct link to it; from the
/// Dock it opens inside the settings window (`openDockModule`).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../routing/routes.dart';
import '../../../../routing/space_panes.dart';
import '../settings_screen_scaffold.dart';
import 'dock_module_page.dart';

class DockModuleScreen extends ConsumerWidget {
  const DockModuleScreen({super.key, required this.moduleId, this.source});

  final String moduleId;

  /// The community source this module was opened from; null is the official
  /// one.
  final String? source;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsScreenScaffold(
    title:
        ref.watch(dockManifestFor(moduleId, source)).valueOrNull?.name ??
        'Module',
    backTooltip: 'Back to Modules',
    backFallback: Routes.spaceSettingsPane(SpacePane.modules),
    scrollable: false,
    padding: EdgeInsets.zero,
    child: DockModulePage(moduleId: moduleId, source: source),
  );
}

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space-wide switch for link preview cards, on the retention and limits
/// pane.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../providers/server_info.dart';
import '../../../../widgets/optimistic_setting_state.dart';
import '../../../../widgets/run_guarded.dart';
import '../../providers/space_settings.dart';
import '../../widgets/settings_save_feedback.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_toggle_row.dart';
import '../../../../widgets/load_error_block.dart';

class LinkPreviewsSection extends ConsumerStatefulWidget {
  const LinkPreviewsSection({super.key});

  @override
  ConsumerState<LinkPreviewsSection> createState() =>
      _LinkPreviewsSectionState();
}

class _LinkPreviewsSectionState extends ConsumerState<LinkPreviewsSection>
    with
        GuardedActionState<LinkPreviewsSection>,
        OptimisticSettingState<LinkPreviewsSection, bool> {
  Future<void> _set(bool enabled) {
    final container = ProviderScope.containerOf(context, listen: false);
    return saveOptimistic(
      enabled,
      whatFailed: 'change link previews',
      action: () async {
        final kept = await container
            .read(apiProvider)
            .setSpaceLinkPreviews(enabled);
        // An older server answers 200 and leaves them off when its operator has not allowed them.
        if (kept != enabled) {
          throw const ConflictException(
            'whoever runs this server has to allow link previews first',
          );
        }
        container.invalidate(serverInfoProvider);
      },
      refresh: spaceLinkPreviewsProvider,
    );
  }

  @override
  Widget build(BuildContext context) {
    final setting = ref.watch(spaceLinkPreviewsProvider);
    ref.listen(spaceLinkPreviewsProvider, (_, next) => retireOptimistic(next));
    final current = optimistic ?? setting.valueOrNull;
    final allowed =
        ref.watch(spaceSettingsProvider).valueOrNull?.linkPreviewsAllowed ??
        true;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: 'Link previews',
          description: 'Cards under messages that contain a link.',
          children: [
            SettingsToggleRow(
              label: 'Preview links',
              description: 'The server fetches each page to build its card.',
              value: allowed && (current ?? false),
              semanticLabel: 'Preview links for the whole Space',
              onChanged: !allowed || current == null || saving ? null : _set,
            ),
            if (!allowed)
              const SettingsSubRow(
                label: 'Whoever runs this server has to allow this first.',
              ),
            if (setting.hasError && current == null)
              LoadErrorBlock(
                message: 'Could not load the current setting.',
                onRetry: () => ref.invalidate(spaceLinkPreviewsProvider),
              ),
          ],
        ),
        SettingsSaveFeedback(
          tick: successTick,
          error: actionError,
          onDismissError: clearActionError,
        ),
      ],
    );
  }
}

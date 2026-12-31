// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Bringing a server in (the owner), keeping up with it, and taking a copy out
/// (an administrator).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../routing/space_panes.dart';
import '../../../discord_sync/widgets/discord_sync_section.dart';
import '../../../move_server/providers/move_server_news.dart';
import '../../../move_server/screens/move_server_screen.dart';
import '../../widgets/settings_link_row.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_sub_pages.dart';
import 'export_screen.dart';

const copiedServerTitle = 'Copied server';

SettingsSubPage importSubPage({required bool hasCopy}) => SettingsSubPage(
  id: SpaceSubPage.import,
  urlId: SpaceSubPage.import,
  title: hasCopy ? copiedServerTitle : moveServerTitle,
  backLabel: 'Back to Import and export',
  builder: (context) => ListView(
    padding: EdgeInsets.only(bottom: SettingsSubPages.bottomInsetOf(context)),
    children: const [MoveServerPane()],
  ),
);

class ImportExportPane extends ConsumerWidget {
  const ImportExportPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOwner = ref.watch(roleLadderProvider).isOwner;
    final hasCopy = isOwner && ref.watch(hasImportProvider);
    final canExport = ref
        .watch(myPermissionsProvider)
        .hasPermission(Perm.administrator);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isOwner)
          SettingsSectionCard(
            children: [
              SettingsLinkRow(
                title: hasCopy ? copiedServerTitle : moveServerTitle,
                detail: hasCopy
                    ? 'What was copied, and copying again.'
                    : 'Import a Discord server or a Slack workspace.',
                onTap: () => SettingsSubPages.of(
                  context,
                ).push(importSubPage(hasCopy: hasCopy)),
              ),
            ],
          ),
        const DiscordSyncSection(),
        if (canExport) const ExportPane(),
      ],
    );
  }
}

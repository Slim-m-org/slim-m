// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space settings pages about what the Space offers: emoji and sounds,
/// messages and files, calls, modules and bots, import and export.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show WidgetRef;
import 'package:slimm_design_system/design_system.dart';

import '../../../../action_labels.dart';
import '../../../../routing/space_panes.dart';
import '../../../move_server/providers/move_server_news.dart';
import '../../providers/space_page_counts.dart';
import '../../providers/space_settings_access.dart';
import '../../widgets/settings_pane.dart';
import '../admin/bot_create.dart';
import '../admin/bots_screen.dart';
import '../admin/dock_screen.dart';
import '../admin/emoji_create.dart';
import '../admin/emoji_screen.dart';
import '../admin/import_export_pane.dart';
import '../admin/performance_screen.dart';
import '../admin/soundboard_create.dart';
import '../admin/soundboard_screen.dart';
import '../admin/space_voice_screen.dart';
import '../admin/webhook_create.dart';
import '../admin/webhooks_screen.dart';

List<SettingsPane> emojiAndSoundsPage(SpaceAccess access) => [
  if (access.canManageServer)
    SettingsPane.tabbed(
      id: SpacePane.emoji,
      label: 'Emoji and sounds',
      icon: AppIcons.smile,
      tabs: [
        SettingsPane(
          id: SpacePane.emoji,
          label: 'Emoji',
          wide: true,
          words: const ['custom emoji', 'stickers'],
          actions: const [
            EmojiCreateButton(),
            SizedBox(width: AppSpacing.s8),
          ],
          builder: (_) => const EmojiPane(),
        ),
        SettingsPane(
          id: SpacePane.sounds,
          label: 'Sounds',
          wide: true,
          words: const ['soundboard', 'clips'],
          actions: const [
            SoundboardCreateButton(),
            SizedBox(width: AppSpacing.s8),
          ],
          builder: (_) => const SoundboardPane(),
        ),
      ],
      words: const ['emoji', 'soundboard'],
    ),
];

List<SettingsPane> messagesAndFilesPage(SpaceAccess access) => [
  if (access.canManageServer)
    SettingsPane(
      id: SpacePane.files,
      label: ActionLabels.messagesAndFiles,
      icon: AppIcons.chat,
      words: const ['retention and limits', 'performance', 'uploads', 'canvas'],
      builder: (_) => const PerformancePane(),
    ),
];

List<SettingsPane> callsPage(SpaceAccess access) => [
  if (access.canManageServer)
    SettingsPane(
      id: SpacePane.calls,
      label: 'Calls',
      icon: AppIcons.voice,
      words: const ['voice and screen share', 'video', 'audio'],
      builder: (_) => const SpaceVoicePane(),
    ),
];

List<SettingsPane> modulesAndBotsPage(SpaceAccess access, WidgetRef ref) => [
  if (access.canManageServer)
    SettingsPane.tabbed(
      id: SpacePane.modules,
      label: 'Modules and bots',
      icon: AppIcons.dock,
      badge: ref.watch(moduleUpdatesCountProvider),
      words: const ['addons', 'apps', 'dock'],
      tabs: [
        SettingsPane(
          id: SpacePane.modules,
          label: 'Modules',
          scrollable: false,
          clearsBottom: true,
          words: const ['addons', 'apps', 'dock', 'games', 'update', 'version'],
          builder: (_) => const DockPane(),
        ),
        SettingsPane(
          id: SpacePane.bots,
          label: 'Bots',
          words: const ['bot token', 'automation'],
          actions: const [
            BotCreateButton(),
            SizedBox(width: AppSpacing.s8),
          ],
          builder: (_) => const BotsPane(),
        ),
        SettingsPane(
          id: SpacePane.webhooks,
          label: 'Webhooks',
          words: const ['integration', 'hook'],
          actions: const [
            WebhookCreateButton(),
            SizedBox(width: AppSpacing.s8),
          ],
          builder: (_) => const WebhooksPane(),
        ),
      ],
    ),
];

List<SettingsPane> importAndExportPage(SpaceAccess access, WidgetRef ref) {
  final hasCopy = access.isOwner && ref.watch(hasImportProvider);
  return [
    if (access.isOwner || access.isAdministrator)
      SettingsPane(
        id: SpacePane.importExport,
        label: 'Import and export',
        icon: AppIcons.moveIntoCategory,
        words: const ['export', 'backup', 'move', 'copy'],
        builder: (_) => const ImportExportPane(),
        subPages: {
          if (access.isOwner)
            SpaceSubPage.import: () => [importSubPage(hasCopy: hasCopy)],
        },
      ),
  ];
}

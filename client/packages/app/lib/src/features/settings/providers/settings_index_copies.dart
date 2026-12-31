// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What search finds in Import and export; see `settings_index.dart`.
library;

import '../../../action_labels.dart';
import '../../../routing/space_panes.dart';
import 'settings_index.dart';

const copiesSettingsIndex = <SettingsEntry>[
  SettingsEntry(
    SpacePane.importExport,
    'Copied server',
    description: 'What was copied, and copying again.',
    keywords: ['discord', 'slack', 'import', 'copy again', 'move'],
    gate: SettingsGate.hasImport,
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.importExport,
    'Import a server',
    description: 'Import a Discord server or a Slack workspace.',
    keywords: ['discord', 'slack', 'import', 'move', 'migrate'],
    gate: SettingsGate.canImport,
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.importExport,
    ActionLabels.keepUpWithDiscord,
    description: 'New messages from Discord appear here automatically.',
    keywords: ['discord', 'sync', 'live', 'bridge', 'replies'],
    gate: SettingsGate.discordSync,
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.importExport,
    'What is copied',
    description: 'Your server or workspace stays as it is.',
    conditional: true,
    keywords: ['discord', 'slack', 'import', 'move server', 'migrate', 'copy'],
    page: SpaceSubPage.import,
    gate: SettingsGate.owner,
  ),
  SettingsEntry(
    SpacePane.importExport,
    'Where is your group now?',
    description: 'We can bring its channels and old messages here.',
    conditional: true,
    keywords: ['discord', 'slack', 'import', 'migrate'],
    page: SpaceSubPage.import,
    gate: SettingsGate.owner,
  ),
  SettingsEntry(
    SpacePane.importExport,
    'Your Slack export',
    description: 'Only an owner or administrator of the workspace can make it.',
    conditional: true,
    keywords: ['slack', 'import', 'zip', 'workspace', 'migrate'],
    page: SpaceSubPage.import,
    gate: SettingsGate.owner,
  ),
  SettingsEntry(
    SpacePane.importExport,
    'Your Discord bot',
    description: 'A bot of your own reads the server for the copy.',
    conditional: true,
    keywords: ['discord', 'import', 'bot token', 'migrate'],
    page: SpaceSubPage.import,
    gate: SettingsGate.owner,
  ),
  SettingsEntry(
    SpacePane.importExport,
    'Copy again',
    description: 'Brings what is new and fills what is missing.',
    conditional: true,
    keywords: ['discord', 'slack', 'import'],
    page: SpaceSubPage.import,
    gate: SettingsGate.owner,
  ),
  SettingsEntry(
    SpacePane.importExport,
    'Show their names',
    description: 'Off shows them as members without a name or picture.',
    conditional: true,
    keywords: ['discord', 'slack', 'privacy', 'imported people'],
    page: SpaceSubPage.import,
    gate: SettingsGate.owner,
  ),
  SettingsEntry(
    SpacePane.importExport,
    'Download a copy',
    description:
        'Channels, messages and files, never direct messages or sign-in data.',
    keywords: ['export this space', 'backup', 'archive', 'portability', 'move'],
  ),
];

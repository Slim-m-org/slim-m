// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What search finds in Name and look, Roles, Reports and Audit; see `settings_index.dart`.
library;

import '../../../routing/space_panes.dart';
import 'settings_index.dart';

/// On a phone a result opens the list of roles, where the right itself is one tap on.
const _inEachRole = 'In each role';

const lookSettingsIndex = <SettingsEntry>[
  SettingsEntry(
    SpacePane.look,
    'Default theme',
    description: 'What members see until they pick their own.',
    keywords: ['appearance', 'colours', 'colors', 'look', 'space default'],
  ),
  SettingsEntry(
    SpacePane.look,
    'Space profile',
    description: 'How the Space looks in invites and setup.',
    keywords: [
      'name',
      'description',
      'branding',
      'customize',
      'customise',
      'landing page',
      'invite preview',
    ],
  ),
  SettingsEntry(SpacePane.look, 'Banner', keywords: ['space banner']),
  SettingsEntry(SpacePane.look, 'Space picture', keywords: ['icon', 'logo']),
  SettingsEntry(
    SpacePane.roles,
    'Messages',
    place: _inEachRole,
    keywords: ['permissions'],
  ),
  SettingsEntry(
    SpacePane.roles,
    'Moderation',
    place: _inEachRole,
    keywords: ['permissions'],
  ),
  SettingsEntry(
    SpacePane.roles,
    'Administrator',
    place: _inEachRole,
    description:
        'Every permission below, in every channel, ignoring overrides.',
    keywords: ['admin', 'permissions'],
  ),
  SettingsEntry(
    SpacePane.roles,
    'Send messages',
    place: _inEachRole,
    description: 'Post in text channels this role can see.',
  ),
  SettingsEntry(
    SpacePane.roles,
    'Manage messages',
    place: _inEachRole,
    description: "Delete and pin other people's messages.",
  ),
  SettingsEntry(
    SpacePane.roles,
    'Attach files',
    place: _inEachRole,
    description: 'Upload images and files.',
    keywords: ['uploads'],
  ),
  SettingsEntry(
    SpacePane.roles,
    'Add reactions',
    place: _inEachRole,
    description: 'React to messages with emoji.',
  ),
  SettingsEntry(
    SpacePane.roles,
    'Manage roles',
    place: _inEachRole,
    description: 'Edit and assign roles below this one.',
    keywords: ['role colour', 'role color'],
  ),
  SettingsEntry(
    SpacePane.roles,
    'Remove members',
    place: _inEachRole,
    description:
        'Remove, time out, mute and rename people; those removed can return.',
    keywords: ['kick', 'timeout', 'nickname'],
  ),
  SettingsEntry(
    SpacePane.roles,
    'Ban members',
    place: _inEachRole,
    description: 'Remove someone and block them from rejoining.',
    keywords: ['ban'],
  ),
  SettingsEntry(
    SpacePane.roles,
    'View moderation history',
    place: _inEachRole,
    description:
        'Read past moderation actions, without the power to take new ones.',
    keywords: ['audit log', 'modlog'],
  ),
  SettingsEntry(SpacePane.reports, 'Reported user', keywords: ['moderation']),
  SettingsEntry(
    SpacePane.reports,
    'Reported message',
    keywords: ['moderation'],
  ),
  SettingsEntry(
    SpacePane.auditLog,
    'Audit log',
    description: 'Every change admins made to this Space.',
    keywords: ['history', 'changes', 'admin', 'log'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.auditLog,
    'Bans and removals',
    description: 'They are in the history of Reports.',
    gate: SettingsGate.moderationHistory,
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.analytics,
    'Record analytics',
    description:
        'Counts messages and server memory use, never per-member activity.',
    keywords: ['stats', 'statistics', 'overview', 'space analytics'],
  ),
  SettingsEntry(SpacePane.analytics, 'Messages, last 30 days'),
  SettingsEntry(SpacePane.analytics, 'Active hours, last 30 days (UTC)'),
];

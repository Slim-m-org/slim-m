// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What search finds in Emoji and sounds, Messages and files, Modules and bots; see `settings_index.dart`.
library;

import '../../../routing/space_panes.dart';
import 'settings_index.dart';

const contentSettingsIndex = <SettingsEntry>[
  SettingsEntry(
    SpacePane.emoji,
    'Create emoji',
    keywords: ['custom emoji', 'upload', 'add emoji', 'import'],
    conditional: true,
  ),
  SettingsEntry(SpacePane.emoji, 'Custom emoji', conditional: true),
  SettingsEntry(
    SpacePane.emoji,
    'Custom emoji limit',
    keywords: ['emoji limit', 'cap', 'maximum'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.sounds,
    'Clips',
    description: 'Short clips members play into a call.',
    keywords: ['soundboard', 'sound', 'audio', 'sfx'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.files,
    'Messages',
    description: 'How long they stay, and link previews.',
  ),
  SettingsEntry(
    SpacePane.files,
    'Keep messages',
    description: 'Older messages are deleted.',
    keywords: [
      'message retention',
      'forever',
      'delete old messages',
      'history',
    ],
  ),
  SettingsEntry(
    SpacePane.files,
    'Link previews',
    description: 'The server fetches each page to build its card.',
    keywords: ['preview links', 'embed', 'unfurl', 'card'],
  ),
  SettingsEntry(
    SpacePane.files,
    'Files',
    description: 'What members can upload.',
    keywords: ['uploads', 'attachments'],
  ),
  SettingsEntry(
    SpacePane.files,
    'Largest file',
    description: 'The largest file a member can upload.',
    keywords: ['attachment size limit', 'upload', 'file size', 'max size'],
  ),
  SettingsEntry(
    SpacePane.files,
    'Compress photos',
    description: 'Large photos are resized and compressed.',
    keywords: [
      'photo compression',
      'image',
      'resize',
      'shrink',
      'upload',
      'heic',
      'jpeg',
    ],
  ),
  SettingsEntry(
    SpacePane.files,
    'Keep originals',
    description: 'Also store each photo as sent, for download.',
    keywords: ['original', 'raw', 'full size'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.files,
    'Photo formats',
    description: 'Which photos get compressed.',
    keywords: ['file types', 'extension', 'jpg', 'png', 'heic', 'webp'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.files,
    'Remove from photos',
    description: 'Hidden details, such as where and when it was taken.',
    keywords: [
      'photo privacy',
      'photo metadata',
      'exif',
      'location',
      'gps',
      'privacy',
      'heic',
    ],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.files,
    'Canvas',
    description: 'What one channel canvas can hold.',
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.files,
    'Objects on one canvas',
    description: 'More objects need more memory.',
    keywords: ['canvas object cap', 'canvas limit'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.modules,
    'Install from a file',
    keywords: ['install module', 'export module', 'addons'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.bots,
    'Bots in this Space',
    description: 'For bot programs you run yourself.',
    keywords: ['bot token', 'bot prefix', 'bot permissions'],
  ),
  SettingsEntry(
    SpacePane.bots,
    'Create bot',
    keywords: ['bot token', 'docker compose', 'compose file', 'ready-made'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.bots,
    'Hide bots',
    keywords: ['member list', 'members', 'roster', 'sidebar'],
  ),
  SettingsEntry(
    SpacePane.webhooks,
    'Create webhook',
    keywords: ['webhooks in this space', 'webhook url', 'integration'],
    conditional: true,
  ),
];

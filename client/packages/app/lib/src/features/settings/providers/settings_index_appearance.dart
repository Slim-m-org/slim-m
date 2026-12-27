// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Appearance pane's half of the settings search index; see
/// `settings_index.dart`.
library;

import 'settings_index.dart';

const _display = 'display';

const appearanceSettingsIndex = <SettingsEntry>[
  SettingsEntry(
    'appearance',
    'Theme',
    description: 'A light or a dark one, or System for both.',
    keywords: [
      'dark mode',
      'light mode',
      'system',
      'night',
      'colors',
      'colours',
    ],
  ),
  SettingsEntry(
    'appearance',
    'Make your own theme',
    description: 'Your own picture and colours.',
    keywords: [
      'custom theme',
      'edit theme',
      'background',
      'background image',
      'wallpaper',
      'picture',
      'image',
      'dim',
      'fade',
      'blur',
      'vignette',
      'opacity',
      'side panels',
    ],
  ),
  SettingsEntry(
    'appearance',
    'All themes',
    description: 'Open, save, share or delete a theme.',
    page: 'themes',
    keywords: [
      'store',
      'gallery',
      'import',
      'export',
      'file',
      'share',
      'credits',
    ],
    conditional: true,
  ),
  SettingsEntry(
    'appearance',
    'Follow Space default',
    keywords: ['theme', 'space default', 'server theme'],
    page: 'themes',
    conditional: true,
    gate: SettingsGate.spaceDefaultTheme,
  ),
  SettingsEntry('appearance', 'Text and layout', keywords: ['font']),
  SettingsEntry(
    'appearance',
    'Interface size',
    keywords: ['scale', 'zoom', 'font size', 'text size', 'bigger', 'smaller'],
  ),
  SettingsEntry(
    'appearance',
    'Message density',
    keywords: ['compact', 'spacing', 'messages'],
  ),
  SettingsEntry(
    'appearance',
    'High contrast',
    description: 'Stronger text and borders, without the picture.',
    keywords: ['accessibility', 'contrast', 'theme'],
  ),
  SettingsEntry(
    'appearance',
    'More display options',
    description: 'Messages, clock, motion and reactions.',
    keywords: ['display'],
  ),
  SettingsEntry('appearance', 'Messages', page: _display),
  SettingsEntry(
    'appearance',
    'Space between groups',
    page: _display,
    keywords: ['spacing'],
  ),
  SettingsEntry('appearance', 'Thread lines', page: _display),
  SettingsEntry(
    'appearance',
    'Reaction size',
    page: _display,
    keywords: ['emoji', 'bigger', 'smaller', 'accessibility'],
  ),
  SettingsEntry(
    'appearance',
    'Badges in member list',
    page: _display,
    keywords: ['members', 'badge', 'modules', 'level'],
  ),
  SettingsEntry(
    'appearance',
    'Sections on profiles',
    page: _display,
    keywords: ['profile', 'level', 'xp', 'modules'],
  ),
  SettingsEntry('appearance', 'General', page: _display),
  SettingsEntry(
    'appearance',
    'Direct messages shown',
    description: 'How many recent conversations the channel list shows.',
    page: _display,
    keywords: ['dm', 'dms', 'sidebar', 'conversations', 'all'],
  ),
  SettingsEntry(
    'appearance',
    'Clock',
    page: _display,
    keywords: ['time', '24 hour', '12 hour'],
  ),
  SettingsEntry(
    'appearance',
    'Motion',
    page: _display,
    keywords: ['animation', 'reduce motion', 'accessibility'],
  ),
];

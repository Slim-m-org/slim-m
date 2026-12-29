// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The joining pane's part of the settings search index; see `settings_index.dart`.
library;

import 'settings_index.dart';

const joiningSettingsIndex = <SettingsEntry>[
  SettingsEntry('joining', 'How to join', keywords: ['joining', 'sign up']),
  SettingsEntry(
    'joining',
    'Who can join',
    keywords: ['join policy', 'public', 'private', 'open', 'invite only'],
  ),
  SettingsEntry(
    'joining',
    'New account limits',
    keywords: ['spam', 'links'],
    conditional: true,
  ),
  SettingsEntry(
    'joining',
    'Waiting to join',
    keywords: ['approve', 'let in', 'request', 'pending'],
    conditional: true,
  ),
  SettingsEntry(
    'joining',
    'Trial accounts',
    keywords: ['guest', 'username only'],
  ),
  SettingsEntry(
    'joining',
    'Pause new members',
    description: 'Nobody new can join, even with an invite.',
    keywords: ['raid', 'lock', 'close'],
    conditional: true,
  ),
  SettingsEntry(
    'joining',
    'New people',
    keywords: ['approval'],
    conditional: true,
  ),
  SettingsEntry(
    'joining',
    'Approve new people',
    description: 'Somebody has to let each new person in.',
    keywords: ['approval', 'verification', 'let in'],
    conditional: true,
  ),
  SettingsEntry(
    'joining',
    'Check for banned people',
    description: 'Whoever may be one of them waits to be let in.',
    keywords: ['ban', 'returning', 'evade'],
    conditional: true,
  ),
  SettingsEntry(
    'joining',
    'Require an old account',
    description: 'New people link the account they had before the move.',
    keywords: ['discord', 'slack', 'known account', 'link'],
    conditional: true,
  ),
  SettingsEntry(
    'joining',
    'Require an email address',
    description: 'New people confirm it with a code.',
    keywords: ['email', 'verification'],
    conditional: true,
  ),
  SettingsEntry('joining', 'Rules', keywords: ['code of conduct']),
  SettingsEntry(
    'joining',
    'Accept the rules first',
    keywords: ['join gate', 'approval', 'verification', 'rules'],
    conditional: true,
  ),
  SettingsEntry('joining', 'Rules channel', conditional: true),
  SettingsEntry('joining', 'Signing in', keywords: ['login', 'sign-in']),
  SettingsEntry(
    'joining',
    'Two-factor authentication',
    description: 'A code on top of the password.',
    keywords: ['2fa', 'totp', 'security'],
  ),
];

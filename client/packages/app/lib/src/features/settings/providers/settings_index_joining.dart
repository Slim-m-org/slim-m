// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What search finds in Joining and invites; see `settings_index.dart`.
/// Whoever may only let people in has the Joining tab with the waiting list alone, so the rest is gated.
library;

import '../../../routing/space_panes.dart';
import 'settings_index.dart';

const joiningSettingsIndex = <SettingsEntry>[
  SettingsEntry(
    SpacePane.joining,
    'Old messages',
    description: 'Members who say imported messages are theirs.',
    keywords: ['claim', 'requests', 'discord', 'slack', 'imported'],
    gate: SettingsGate.administrator,
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.joining,
    'Waiting to join',
    keywords: ['approve', 'let in', 'request', 'pending'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.joining,
    'How to join',
    keywords: ['joining', 'sign up'],
    conditional: true,
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.joining,
    'Pause new members',
    description: 'Nobody new can join, even with an invite.',
    keywords: ['raid', 'lock', 'close'],
    conditional: true,
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.joining,
    'Who can join',
    keywords: ['join policy', 'public', 'private', 'open', 'invite only'],
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.joining,
    'Members can invite',
    description: 'Any member can make a one-use link for a day.',
    keywords: ['friend', 'who can invite'],
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.joining,
    'Approve new people',
    description: 'New members wait for approval.',
    keywords: ['approval', 'verification', 'let in', 'new people'],
    conditional: true,
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.joining,
    'Invited people skip the approval',
    description: 'If the inviter can approve members.',
    keywords: ['invite'],
    conditional: true,
    gate: SettingsGate.manageServer,
  ),
  // The fold and what is in it, which is on screen only while it is open.
  SettingsEntry(
    SpacePane.joining,
    'More checks',
    keywords: ['verification', 'security'],
    conditional: true,
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.joining,
    'Check for banned people',
    description: 'Possible matches wait for approval.',
    keywords: ['ban', 'returning', 'evade'],
    conditional: true,
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.joining,
    'Require an old account',
    description: 'New members link their account from before the move.',
    keywords: ['discord', 'slack', 'known account', 'link'],
    conditional: true,
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.joining,
    'Require an email address',
    description: 'New people confirm it with a code.',
    keywords: ['email', 'verification'],
    conditional: true,
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.joining,
    'New account limits',
    keywords: ['spam', 'links'],
    conditional: true,
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.joining,
    'Trial accounts',
    keywords: ['guest', 'username only'],
    conditional: true,
    gate: SettingsGate.manageServer,
  ),
  SettingsEntry(
    SpacePane.invites,
    'Past invites',
    keywords: ['expired', 'revoked', 'used'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.welcome,
    'Welcome message',
    keywords: ['greeter', 'greeting', 'new member', 'join'],
  ),
  SettingsEntry(
    SpacePane.welcome,
    'Welcome new members',
    description: 'Posts once in a channel when someone joins.',
    keywords: ['greeter', 'greeting'],
  ),
  SettingsEntry(SpacePane.welcome, 'Welcome channel', keywords: ['greeter']),
  SettingsEntry(SpacePane.welcome, 'Rules', keywords: ['code of conduct']),
  SettingsEntry(
    SpacePane.welcome,
    'Accept the rules first',
    keywords: ['join gate', 'approval', 'verification', 'rules'],
    conditional: true,
  ),
  SettingsEntry(SpacePane.welcome, 'Rules channel', conditional: true),
];

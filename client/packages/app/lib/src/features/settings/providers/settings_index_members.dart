// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What search finds in Members; see `settings_index.dart`.
library;

import '../../../routing/space_panes.dart';
import 'settings_index.dart';

const membersSettingsIndex = <SettingsEntry>[
  SettingsEntry(
    SpacePane.members,
    'Order',
    description: 'People who hide being online show here too.',
    keywords: ['sort', 'longest ago', 'last online', 'inactive', 'purge'],
  ),
  SettingsEntry(
    SpacePane.signingIn,
    'Password reset code',
    description: 'For a member who is locked out.',
    keywords: ['password reset', 'reset codes', 'recovery', 'locked out'],
    gate: SettingsGate.administrator,
  ),
  SettingsEntry(
    SpacePane.signingIn,
    'Two-factor authentication',
    description: 'A code on top of the password.',
    keywords: ['2fa', 'totp', 'security'],
  ),
];

// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space settings half of the settings search index, one list per part of
/// its nav; see `settings_index.dart`. Pages and tabs are found by name without
/// an entry here (`settings_pane_names.dart`).
library;

import 'settings_index.dart';
import 'settings_index_calls.dart';
import 'settings_index_content.dart';
import 'settings_index_copies.dart';
import 'settings_index_joining.dart';
import 'settings_index_look.dart';
import 'settings_index_members.dart';
import 'settings_index_server.dart';

const spaceSettingsIndex = <SettingsEntry>[
  ...lookSettingsIndex,
  ...contentSettingsIndex,
  ...callsSettingsIndex,
  ...joiningSettingsIndex,
  ...membersSettingsIndex,
  ...serverSettingsIndex,
  ...copiesSettingsIndex,
];

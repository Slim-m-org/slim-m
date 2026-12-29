// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where module output shows for every member, set by an admin for the Space.
///
/// Read from `/version`, which every member can read, and re-read when the
/// server says the setting changed.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/live_events.dart';
import '../../settings/providers/settings_actions.dart';
import '../../../providers/preference_controller.dart';

final moduleDisplayProvider = FutureProvider<api.Version>((ref) {
  followLive(ref, (event) => event is api.SpaceSettingsChanged);
  return ref.watch(settingsActionsProvider).version();
});

const moduleMemberBadgesKey = 'slimm.modules.show_member_badges';
const moduleProfileSectionsKey = 'slimm.modules.show_profile_sections';

/// One person's own switch, on until they turn it off; kept per Space and device.
class PersonalModuleDisplay extends BoolPreferenceController {
  PersonalModuleDisplay(String key) : super(storageKey: key, fallback: true);
}

final personalMemberBadgesProvider =
    NotifierProvider<PersonalModuleDisplay, bool>(
      () => PersonalModuleDisplay(moduleMemberBadgesKey),
    );

final personalProfileSectionsProvider =
    NotifierProvider<PersonalModuleDisplay, bool>(
      () => PersonalModuleDisplay(moduleProfileSectionsKey),
    );

/// What the Space allows, which a personal switch can only narrow.
final spaceMemberBadgesProvider = Provider<bool>(
  (ref) => ref.watch(
    moduleDisplayProvider.select(
      (v) => v.valueOrNull?.moduleMemberBadges ?? false,
    ),
  ),
);

final spaceProfileSectionsProvider = Provider<bool>(
  (ref) => ref.watch(
    moduleDisplayProvider.select(
      (v) => v.valueOrNull?.moduleProfileSections ?? true,
    ),
  ),
);

/// Module badges beside names in the member list: the Space allows them and this person has not hidden them.
final moduleMemberBadgesShownProvider = Provider<bool>(
  (ref) =>
      ref.watch(spaceMemberBadgesProvider) &&
      ref.watch(personalMemberBadgesProvider),
);

/// Module sections on profile cards: the Space allows them and this person has not hidden them.
final moduleProfileSectionsShownProvider = Provider<bool>(
  (ref) =>
      ref.watch(spaceProfileSectionsProvider) &&
      ref.watch(personalProfileSectionsProvider),
);

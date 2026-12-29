// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The settings a new Space starts with for what it is for. This is the only place that says so.
library;

import 'package:slimm_api/api.dart';

/// What a new owner says the Space is for. Nothing keeps the answer; it only picks [startingValues].
enum SpacePurpose { friends, work }

/// What [purpose] sets that a new Space does not have already; null when there is nothing to set.
SpaceSettingsUpdate? startingValues(SpacePurpose purpose) => switch (purpose) {
  SpacePurpose.friends => null,
  SpacePurpose.work => const SpaceSettingsUpdate(soundboardEnabled: false),
};

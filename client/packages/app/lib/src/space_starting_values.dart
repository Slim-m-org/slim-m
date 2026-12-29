// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The settings a Space starts with for what it is for. This list is the only place that says so.
library;

import 'package:slimm_api/api.dart';

/// Every setting [SpacePurpose] has a say in; a new one is a value here and an arm in each switch.
enum StartingValue {
  soundboard('Soundboard in calls'),
  strongNoiseSuppression('Strong noise suppression');

  const StartingValue(this.label);

  final String label;

  bool startsAt(SpacePurpose purpose) => switch (this) {
    soundboard => purpose == SpacePurpose.friends,
    strongNoiseSuppression => purpose == SpacePurpose.work,
  };

  bool of(SpaceSettings settings) => switch (this) {
    soundboard => settings.soundboardEnabled,
    strongNoiseSuppression => settings.strongNoiseSuppression,
  };
}

/// What [settings] has set another way than a Space for [purpose] starts with.
List<StartingValue> startingDifferences(
  SpaceSettings settings,
  SpacePurpose purpose,
) => [
  for (final value in StartingValue.values)
    if (value.of(settings) != value.startsAt(purpose)) value,
];

/// Writes [purpose] when [names] it, and sets each of [values] to how a Space for it starts.
SpaceSettingsUpdate startingUpdate(
  SpacePurpose purpose, {
  required Iterable<StartingValue> values,
  bool names = true,
}) {
  bool? startFor(StartingValue value) =>
      values.contains(value) ? value.startsAt(purpose) : null;
  return SpaceSettingsUpdate(
    purpose: names ? purpose : null,
    soundboardEnabled: startFor(StartingValue.soundboard),
    strongNoiseSuppression: startFor(StartingValue.strongNoiseSuppression),
  );
}

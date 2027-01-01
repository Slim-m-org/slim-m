// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The hysteresis behind the unstable-connection hint.
library;

/// How long a stream must stay bad before the hint shows.
const Duration kPoorSustain = Duration(seconds: 5);

/// How long it must stay clearly good before the hint goes.
const Duration kRecoverSustain = Duration(seconds: 10);

/// Samples land a little short of their nominal interval, so a run counts a bit early.
const double _intervalTolerance = 0.5;

/// Turns a run of good or bad intervals into a hint that does not flicker.
class QualityGate {
  bool poor = false;
  double _badFor = 0;
  double _goodFor = 0;

  /// Whether the last interval was bad, sustained or not.
  bool get stumbling => _badFor > 0;

  /// Feeds one interval; true when [poor] changed. An interval that is neither
  /// bad nor clear breaks both runs.
  bool update({
    required double seconds,
    required bool bad,
    required bool clear,
  }) {
    _badFor = bad ? _badFor + seconds : 0;
    _goodFor = clear ? _goodFor + seconds : 0;
    if (!poor &&
        _badFor >= kPoorSustain.inMilliseconds / 1000 - _intervalTolerance) {
      poor = true;
      return true;
    }
    if (poor &&
        _goodFor >=
            kRecoverSustain.inMilliseconds / 1000 - _intervalTolerance) {
      poor = false;
      return true;
    }
    return false;
  }

  void reset() {
    poor = false;
    _badFor = 0;
    _goodFor = 0;
  }
}

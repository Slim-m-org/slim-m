// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picks the input gate threshold from the live level readings, for the
/// "Automatic" sensitivity; see docs/voice-input-gate.md.
library;

import 'dart:math' as math;

import 'input_gate.dart';

/// Readings at or below this are digital silence: a muted device, or a pause a suppressor emptied.
const double _kSilenceDb = kInputFloorDb + 1;

/// How far the loud readings must stand above the floor for the window to hold speech.
const double _kSpeechSpreadDb = 12;

/// Places the gate threshold from the live level readings, for the
/// "Automatic" sensitivity.
///
/// The noise floor is a low percentile of the recent readings, digital
/// silence included: under strong suppression the pauses are silent, and
/// leaving them out made the speech look like the floor and pushed the line
/// up to clip soft word starts. When the window also holds speech (a loud
/// share well above the floor) the line is kept a fixed distance under the
/// speech level too, so a loud talker is not left with a line far below their
/// voice. A window of nothing but silence says nothing and holds the line.
class NoiseFloorEstimator {
  NoiseFloorEstimator({
    this.initialThresholdDb = kDefaultInputThresholdDb,
    this.windowSamples = 240,
    this.warmupSamples = 60,
    this.percentile = 0.2,
    this.speechPercentile = 0.9,
    this.marginDb = 12,
    this.speechGapDb = 24,
    this.minThresholdDb = -60,
    this.maxThresholdDb = -38,
    this.riseDbPerSample = 0.15,
    this.fallDbPerSample = 0.05,
  }) : _thresholdDb = initialThresholdDb;

  /// Where the threshold sits until [warmupSamples] readings have arrived.
  final double initialThresholdDb;

  /// How many readings the percentile looks over; 240 is 12 s at 50 ms.
  final int windowSamples;
  final int warmupSamples;

  /// Which share of the window counts as noise rather than speech.
  final double percentile;

  /// Which share of the window marks the speech level when there is speech.
  final double speechPercentile;

  /// How far above the floor the threshold sits.
  final double marginDb;

  /// How far under the speech level the threshold may sit, so a soft word
  /// start still crosses it.
  final double speechGapDb;

  /// Never opens on near-silence or swallows quiet speech.
  final double minThresholdDb;
  final double maxThresholdDb;

  /// Per-reading step limits: it rises faster than it falls, so a fan
  /// starting is caught sooner than a room going quiet is trusted.
  final double riseDbPerSample;
  final double fallDbPerSample;

  final _window = <({double levelDb, int weight})>[];
  int _weight = 0;
  double _thresholdDb;

  double get thresholdDb => _thresholdDb;

  /// The current noise floor, or null before the warm-up is over or while
  /// the device is silent.
  double? get floorDb => _read()?.floor;

  /// The speech level the window holds, or null when it holds none.
  double? get speechDb => _read()?.speech;

  /// Feeds one reading covering [interval] and returns the threshold to use
  /// now. The window and the step limits count 50 ms samples, so a slower
  /// poll counts for as many as it spans.
  double add(
    double levelDb, {
    Duration interval = kInputGateDisplayInterval,
  }) {
    final weight = math.max(
      1,
      interval.inMicroseconds ~/ kInputGateDisplayInterval.inMicroseconds,
    );
    _window.add((levelDb: math.max(levelDb, kInputFloorDb), weight: weight));
    _weight += weight;
    while (_weight > windowSamples && _window.length > 1) {
      _weight -= _window.removeAt(0).weight;
    }
    final read = _read();
    if (read == null) return _thresholdDb;
    var target = read.floor + marginDb;
    if (read.speech case final speech?) {
      target = math.max(target, speech - speechGapDb);
    }
    target = target.clamp(minThresholdDb, maxThresholdDb);
    final step =
        (target > _thresholdDb ? riseDbPerSample : fallDbPerSample) * weight;
    final delta = (target - _thresholdDb).clamp(-step, step);
    _thresholdDb += delta;
    return _thresholdDb;
  }

  /// Forgets the window and restarts from [thresholdDb].
  void reset(double thresholdDb) {
    _window.clear();
    _weight = 0;
    _thresholdDb = thresholdDb;
  }

  /// The floor and, when the window holds speech, its level; null while
  /// warming up or when every reading is silence, which says nothing.
  ({double floor, double? speech})? _read() {
    if (_weight < warmupSamples) return null;
    if (_window.every((e) => e.levelDb <= _kSilenceDb)) return null;
    final floor = _pick(_window, percentile);
    final speech = _pick(_window, speechPercentile);
    return (
      floor: floor,
      speech: speech - floor >= _kSpeechSpreadDb ? speech : null,
    );
  }

  static double _pick(
      List<({double levelDb, int weight})> entries, double share) {
    final sorted = [...entries]..sort((a, b) => a.levelDb.compareTo(b.levelDb));
    final total = sorted.fold<int>(0, (sum, e) => sum + e.weight);
    final target = (total - 1) * share;
    var seen = 0;
    for (final entry in sorted) {
      seen += entry.weight;
      if (seen > target) return entry.levelDb;
    }
    return sorted.last.levelDb;
  }
}
